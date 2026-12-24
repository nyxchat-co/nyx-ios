import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import os

/// Encoded image bytes that sniff as JPEG or PNG, ready for `HardenedImageDecoder.decode`.
struct ImageSource: Sendable {
  let format: ImageFormat
  /// Opens the bytes from their first one. Called once per decode, on the decoder's worker.
  let open: @Sendable () throws -> any BlobByteSource

  /// `bytes`, when their first bytes are JPEG or PNG; nil otherwise.
  static func of(_ bytes: Data) -> ImageSource? {
    ImageFormat.of(MediaSniffer.sniff([UInt8](bytes.prefix(MediaSniffer.headSize)))).map {
      format in ImageSource(format: format) { DataByteSource(bytes) }
    }
  }

  /// `bytes`, when their first bytes are JPEG, PNG or WebP: the formats of a picture a link
  /// preview fetched; nil otherwise.
  static func ofLinkPreview(_ bytes: Data) -> ImageSource? {
    ImageFormat.ofLinkPreview(MediaSniffer.sniff([UInt8](bytes.prefix(MediaSniffer.headSize)))).map
    {
      format in ImageSource(format: format) { DataByteSource(bytes) }
    }
  }

  /// A stream whose first bytes the caller has already sniffed as `format`. The decoder checks
  /// them again.
  static func sniffed(
    _ format: ImageFormat, open: @escaping @Sendable () throws -> any BlobByteSource
  )
    -> ImageSource
  {
    ImageSource(format: format, open: open)
  }
}

/// Decodes a peer's image or thumbnail (`docs/protocols/attachments.md`, "On the device"): the iOS
/// counterpart of nyx-android's `IsolatedImageDecoder`, which decodes in an isolated process. iOS
/// has no such process for an app, so this runs `ImageDecodeEngine` in the app's own, behind the
/// same caps: the request, the byte cap, the format sniffed from the first bytes, and the header's
/// dimensions are all checked before ImageIO decodes a pixel (docs/parity.md, Image decoder
/// isolation).
///
/// - **One at a time.** Decodes run one after the other, each on a worker thread of its own, off
///   the cooperative pool.
/// - **Timeout.** A decode with no image after `decodeTimeout` fails with
///   `DecodeFailure.timeout`. The decode cannot be stopped in-process: its worker runs on to its
///   end and its image is dropped, and the next decode runs at once on a worker of its own, as
///   Android's binds a fresh process instead of waiting behind the hung one.
/// - **Cancellation.** A caller that stops waiting gets `CancellationError` at once, and its
///   worker is left behind as after a timeout.
/// - **Workers left behind.** At most `maxWorkers` workers are alive at once: the decode's own and
///   one left behind. A decode that finds more left behind starts its worker once one of them
///   ends, within its own `decodeTimeout`, so decodes that hung or lost their caller never pile up
///   their bytes and buffers in memory. Android's ends the process instead, so at most one decode
///   is ever alive there.
///
/// It holds no key and reads no store, so it may be built at any time.
public final class HardenedImageDecoder: Sendable {
  /// How long one decode may take, from its start to its last pixel.
  static let decodeTimeout = Duration.milliseconds(5_000)
  /// How many workers may be alive at once: the one decoding for the caller, and one left behind
  /// by a timeout or a cancellation.
  static let maxWorkers = 2

  private let decodeOnWorker: @Sendable (DecodeRequest, ImageSource) throws -> DecodeResult
  private let startWorker: @Sendable (@escaping @Sendable () -> Void) -> Void
  private let clock: any Clock<Duration>
  private let timeout: Duration
  private let lock = AsyncLock()
  private let workers = Workers(limit: HardenedImageDecoder.maxWorkers)

  /// The app's decoder: `ImageDecodeEngine` on a global dispatch queue, timed by the continuous
  /// clock.
  public convenience init() {
    self.init(clock: ContinuousClock())
  }

  /// A decoder that runs `decode` through `startWorker`, which must call the closure it is given
  /// off the caller's thread, and times it on `clock`.
  init(
    decode: @escaping @Sendable (DecodeRequest, ImageSource) throws -> DecodeResult = {
      try ImageDecodeEngine().decode($0, $1)
    },
    startWorker: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = {
      DispatchQueue.global(qos: .userInitiated).async(execute: $0)
    },
    clock: any Clock<Duration>,
    timeout: Duration = HardenedImageDecoder.decodeTimeout
  ) {
    decodeOnWorker = decode
    self.startWorker = startWorker
    self.clock = clock
    self.timeout = timeout
  }

  /// Decodes `source` as `kind` to fit `targetWidth` × `targetHeight`, keeping its aspect ratio
  /// and never enlarging it.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled first; what opening or reading
  ///   `source` throws.
  func decode(_ source: ImageSource, kind: DecodeKind, targetWidth: Int, targetHeight: Int)
    async throws -> DecodeResult
  {
    let request = DecodeRequest(
      kind: kind, format: source.format, targetWidth: targetWidth, targetHeight: targetHeight)
    if let problem = request.problem() { return .failed(problem) }
    return try await lock.withLock { try await race(request, source) }
  }

  /// The worker's result, a timeout or the caller's cancellation, whichever comes first. The
  /// worker starts once `workers` has room for it; the timeout counts from before that.
  private func race(_ request: DecodeRequest, _ source: ImageSource) async throws -> DecodeResult {
    let reply = FirstReply()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard reply.waitWith(continuation) else { return }
        let decode = decodeOnWorker
        let startWorker = startWorker
        let workers = workers
        let ticket = workers.start {
          // Room that comes after the reply starts no decode, and goes to the next in line
          guard !reply.isDone else { return workers.ended() }
          startWorker {
            reply.resume(with: Result { try decode(request, source) })
            workers.ended()
          }
        }
        reply.onDone { workers.withdraw(ticket) }
        let clock = clock
        let timeout = timeout
        let timer = Task {
          do {
            try await clock.sleep(for: timeout)
          } catch {
            return
          }
          reply.resume(with: .success(.failed(.timeout)))
        }
        reply.onDone { timer.cancel() }
      }
    } onCancel: {
      reply.resume(with: .failure(CancellationError()))
    }
  }
}

/// The decoder's workers alive, the one decoding for the caller and those left behind, at most
/// `limit` at once. A start that finds them all alive waits in line until one ends, unless it is
/// withdrawn first.
private final class Workers: Sendable {
  private struct State: Sendable {
    var alive = 0
    var nextTicket = 0
    var waiting: [(ticket: Int, start: @Sendable () -> Void)] = []
  }

  private let limit: Int
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(limit: Int) {
    self.limit = limit
  }

  /// Calls `start` now when a worker may start, or once one ends; `start` then owns that room and
  /// calls `ended()` when its worker ends, or at once when it starts none.
  ///
  /// - Returns: The ticket that withdraws `start` while it waits.
  func start(_ start: @escaping @Sendable () -> Void) -> Int {
    let (ticket, startsNow) = state.withLock { state in
      defer { state.nextTicket += 1 }
      guard state.alive < limit else {
        state.waiting.append((state.nextTicket, start))
        return (state.nextTicket, false)
      }
      state.alive += 1
      return (state.nextTicket, true)
    }
    if startsNow { start() }
    return ticket
  }

  /// Takes the start of `ticket` out of line, if it still waits there.
  func withdraw(_ ticket: Int) {
    state.withLock { $0.waiting.removeAll { $0.ticket == ticket } }
  }

  /// A worker ended: its room goes to the first start in line, or is free.
  func ended() {
    let next = state.withLock { state -> (@Sendable () -> Void)? in
      guard !state.waiting.isEmpty else {
        state.alive -= 1
        return nil
      }
      return state.waiting.removeFirst().start
    }
    next?()
  }
}

/// The one continuation of a decode, resumed by whichever of the worker, the timer and the
/// cancellation comes first; the others find it gone. What waits for the first reply, the timer
/// and a worker's start still in line, is then let go of.
private final class FirstReply: Sendable {
  private struct State: Sendable {
    var continuation: CheckedContinuation<DecodeResult, any Error>?
    /// What came before there was a continuation to resume: only a cancellation can.
    var early: Result<DecodeResult, any Error>?
    var isDone = false
    var onDone: [@Sendable () -> Void] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Keeps `continuation` for the first reply; false, after resuming it, when one came already.
  func waitWith(_ continuation: CheckedContinuation<DecodeResult, any Error>) -> Bool {
    let early: Result<DecodeResult, any Error>? = state.withLock { state in
      if let early = state.early { return early }
      state.continuation = continuation
      return nil
    }
    guard let early else { return true }
    continuation.resume(with: early)
    return false
  }

  /// Whether the first reply came.
  var isDone: Bool { state.withLock { $0.isDone } }

  /// Keeps `action` to run at the first reply, or runs it now when that came already.
  func onDone(_ action: @escaping @Sendable () -> Void) {
    let isDone = state.withLock { state in
      if !state.isDone { state.onDone.append(action) }
      return state.isDone
    }
    if isDone { action() }
  }

  func resume(with result: Result<DecodeResult, any Error>) {
    let (continuation, onDone) = state.withLock {
      state -> (CheckedContinuation<DecodeResult, any Error>?, [@Sendable () -> Void]) in
      if state.isDone { return (nil, []) }
      state.isDone = true
      defer { state.onDone = [] }
      guard let continuation = state.continuation else {
        state.early = result
        return (nil, state.onDone)
      }
      state.continuation = nil
      return (continuation, state.onDone)
    }
    for action in onDone { action() }
    continuation?.resume(with: result)
  }
}
