import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import os

/// A finalised voice note in `tmp/`: plaintext until it is encrypted into a draft
/// (`VoiceDrafts.finalise(_:)`).
///
/// Its description leaves out the file.
public final class VoiceRecording: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// An `audio/mp4` file under `tmp/`.
  public let file: URL

  /// What was recorded, from the samples: 1 to 1 800 000 ms.
  public let durationMs: Int64

  /// 1 to 100 bytes.
  public let waveform: [UInt8]

  public init(file: URL, durationMs: Int64, waveform: [UInt8]) {
    self.file = file
    self.durationMs = durationMs
    self.waveform = waveform
  }

  public var description: String {
    "VoiceRecording(durationMs=\(durationMs), waveform=\(waveform.count))"
  }

  public var debugDescription: String { description }
}

/// What `VoiceRecorder.start()` came to. The raw value is the Kotlin name.
public enum RecordingStart: String, Sendable, Hashable, CaseIterable {
  case started = "STARTED"

  /// A recording is running already.
  case busy = "BUSY"

  /// No microphone grant, or the microphone did not open or start.
  case noMicrophone = "NO_MICROPHONE"

  /// The AAC encoder or the file did not start.
  case noEncoder = "NO_ENCODER"
}

/// Where `VoiceRecorder` is.
public enum VoiceRecorderState: Sendable, Hashable {
  case idle

  /// Recording, `elapsedMs` so far by the samples; `level` is the loudest sample of the last read,
  /// 0 to 1.
  case recording(elapsedMs: Int64, level: Float = 0)

  /// Paused after `elapsedMs`: the microphone is off and no sample is kept until
  /// `VoiceRecorder.resume()`.
  case paused(elapsedMs: Int64)

  /// Stopped by itself, at the 30-minute limit or because the microphone failed, after
  /// `elapsedMs`; the file is finalised and `VoiceRecorder.stop()` hands it over.
  case ended(elapsedMs: Int64)
}

/// Records a voice note (`docs/protocols/attachments.md`, "On the device", the voice row): the
/// microphone's mono 16-bit PCM (`VoiceAudioSource`) goes through AAC-LC at 32 kbit/s
/// (`VoiceEncoder`) into `VoiceMp4Writer`, which writes a file under `tmp/`. `AVAudioRecorder` is
/// not used: it stamps the container's times from the clock, as Android's `MediaRecorder` does.
///
/// - **No time and no metadata in the file.** Every container time is zero, and no `udta`, `meta`
///   or `uuid` box is written (`VoiceMp4Writer`). The moov goes at the end, after the samples, so
///   no space is reserved for it at the start.
/// - **The waveform** is the loudest sample of each 50 ms window, taken as the samples arrive and
///   reduced to at most 100 bytes at the end (`VoiceWaveform`).
/// - **Pausing.** `pause()` turns the microphone off and `resume()` on again; the recording loop
///   keeps one count of samples across them, so the encoder's timestamps run on without a gap and
///   the file stays one valid MP4 whose length is the time recorded, not the time paused. A
///   microphone that does not restart ends the recording with what it has.
/// - **Stopping.** `stop()` ends the recording, whatever the reason the caller has, and finalises
///   the file: the encoder takes the end of the stream and the writer writes the moov. The app lock
///   ends it through `discardForLock()`, which deletes the file instead of handing it over. The
///   recording also stops by itself after `maxDurationMs` (30 minutes) of samples, or when
///   the microphone fails or keeps handing over nothing (`maxEmptyReads` reads in a row); it is
///   finalised at once, the state turns `.ended`, and `stop()` hands it over. The microphone is
///   released as soon as the recording ends.
/// - **Failures.** An encoder or writer failure, or a recording with no sample, leaves nothing:
///   the file is deleted and `stop()` returns nil. A caller that is cancelled while `stop()` waits
///   leaves nothing either: the finalised file is deleted, since nobody will take it.
///
/// The recording loop runs on a thread of its own, as Android's runs on its IO dispatcher, so it
/// does not end with the caller of `start()` and its blocking reads hold no task. One recording at
/// a time. No sample, file name or value reaches a log.
public final class VoiceRecorder: Sendable {
  /// 30 minutes.
  public static let maxDurationMs = VoiceRecordingLimits.maxDurationMs

  /// A blocking read that hands over nothing this often in a row means the platform stopped the
  /// microphone.
  static let maxEmptyReads = 10

  private let openSource: @Sendable () throws -> (any VoiceAudioSource)?
  private let newEncoder: @Sendable () throws -> any VoiceEncoder
  private let newTmpFile: @Sendable () throws -> URL
  private let maxDurationMs: Int64
  private let lock = AsyncLock()
  private let session = OSAllocatedUnfairLock<Session?>(initialState: nil)
  private let stateCell = StateCell<VoiceRecorderState>(.idle)
  private let log = NyxLog(.attachments)

  init(
    openSource: @escaping @Sendable () throws -> (any VoiceAudioSource)?,
    newEncoder: @escaping @Sendable () throws -> any VoiceEncoder,
    newTmpFile: @escaping @Sendable () throws -> URL,
    maxDurationMs: Int64 = VoiceRecorder.maxDurationMs
  ) {
    self.openSource = openSource
    self.newEncoder = newEncoder
    self.newTmpFile = newTmpFile
    self.maxDurationMs = maxDurationMs
  }

  /// The recorder of the app: the microphone through `AVAudioEngine` once `microphone` is
  /// granted, the AAC encoder of `AVAudioConverter`, and files under `tmp/` of `files`.
  public convenience init(files: any MediaFileStore, microphone: any MicrophoneAccess) {
    self.init(
      openSource: { try AudioEngineVoiceSource.open(access: microphone) },
      newEncoder: { AudioConverterVoiceEncoder() },
      newTmpFile: { try files.newTmpFile() })
  }

  /// Idle, recording, or ended by itself and waiting for `stop()`.
  public var state: VoiceRecorderState { stateCell.value }

  /// The current state, then every change, until the caller stops iterating.
  public func states() -> AsyncStream<VoiceRecorderState> { stateCell.observe() }

  /// Opens the microphone, the encoder and a new file under `tmp/`, and starts recording into
  /// them. The opening is not cancellable, and a caller cancelled meanwhile gets nothing started:
  /// the microphone is released again before the cancellation goes on. The opening runs off the
  /// caller, on a queue of its own, since it blocks while the microphone opens.
  ///
  /// - Throws: `CancellationError` only.
  public func start() async throws -> RecordingStart {
    try await lock.withLock {
      if session.withLock({ $0 != nil }) { return .busy }
      let opening = await Self.offCaller { self.open() }
      if Task.isCancelled {
        if case .opened(let opened) = opening { await Self.offCaller { opened.close() } }
        throw CancellationError()
      }
      let opened: Opened
      switch opening {
      case .failed(let result): return result
      case .opened(let value): opened = value
      }
      let current = Session(source: opened.source)
      stateCell.value = .recording(elapsedMs: 0)
      session.withLock { $0 = current }
      let thread = Thread { [self] in
        _ = current.result.complete(
          record(opened, stopRequested: current.stopRequested, paused: current.paused))
      }
      thread.name = "VoiceRecorder"
      thread.qualityOfService = .userInitiated
      thread.start()
      return .started
    }
  }

  /// Turns the microphone off and keeps what was recorded; the state turns `.paused` as the loop
  /// sees it.
  public func pause() async throws {
    try await lock.withLock { session.withLock { $0?.paused.withLock { $0 = true } } }
  }

  /// Turns the microphone on again, to record on into the same file.
  public func resume() async throws {
    try await lock.withLock { session.withLock { $0?.paused.withLock { $0 = false } } }
  }

  /// Stops the recording, or takes the one that ended by itself, and hands over its finalised
  /// file.
  ///
  /// - Returns: the recording, or nil when none was running, nothing was recorded, or finalising
  ///   failed.
  /// - Throws: `CancellationError` when the caller is cancelled first; the file is then deleted
  ///   once it is finalised.
  public func stop() async throws -> VoiceRecording? {
    try await lock.withLock {
      guard let current = takeSession() else { return nil }
      defer { stateCell.value = .idle }
      do {
        return try await current.result.value()
      } catch {
        // Nobody will take the file: it goes once it is finalised
        Task.detached { Self.delete(try? await current.result.value()) }
        throw error
      }
    }
  }

  /// `stop()` for the app lock: the recording ends, or the one that ended by itself is
  /// taken, and its file is deleted instead of handed over.
  public func discard() async throws {
    let recording = try await stop()
    Self.delete(recording)
  }

  /// `discard()` from the app lock's `onLocked()`, which must not suspend: with no `start()` or
  /// `stop()` holding the recorder, the microphone is told to stop before this returns; otherwise
  /// right after them, as with Android's `discard()` started undispatched. A `stop()` under way
  /// hands its file over as usual, and `VoiceDrafts.finalise(_:)` refuses it while the session is
  /// locked.
  ///
  /// - Returns: the task that ends once the file is deleted, for the lock's suspending part to
  ///   wait for.
  @discardableResult
  public func discardForLock() -> Task<Void, Never> {
    guard lock.tryLock() else { return Task { try? await self.discard() } }
    let current = takeSession()
    return Task {
      defer { lock.unlock() }
      guard let current else { return }
      defer { stateCell.value = .idle }
      do {
        Self.delete(try await current.result.value())
      } catch {
        Task.detached { Self.delete(try? await current.result.value()) }
      }
    }
  }

  /// Takes the session, if there is one, and tells its microphone to stop.
  private func takeSession() -> Session? {
    guard
      let current = session.withLock({ session -> Session? in
        defer { session = nil }
        return session
      })
    else { return nil }
    current.stopRequested.withLock { $0 = true }
    current.source.stop()
    return current
  }

  private static func delete(_ recording: VoiceRecording??) {
    guard case .some(.some(let recording)) = recording else { return }
    try? FileManager.default.removeItem(at: recording.file)
  }

  /// `body` on a queue of its own; not cancellable.
  private static func offCaller<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: body()) }
    }
  }

  /// One recording: its microphone, whether it was asked to stop, and what it came to.
  private final class Session: Sendable {
    let source: any VoiceAudioSource
    let stopRequested = OSAllocatedUnfairLock(initialState: false)
    let paused = OSAllocatedUnfairLock(initialState: false)
    let result = AsyncOneShot<VoiceRecording?>()

    init(source: any VoiceAudioSource) {
      self.source = source
    }
  }

  private enum Opening: Sendable {
    case opened(Opened)
    case failed(RecordingStart)
  }

  /// The microphone, started, and the encoder and the file behind the writer, opened before the
  /// microphone starts.
  ///
  /// `@unchecked Sendable`: the encoder and the writer are handed from the opening to the
  /// recording thread once, and used by one of them at a time.
  private final class Opened: @unchecked Sendable {
    let source: any VoiceAudioSource
    let encoder: any VoiceEncoder
    let file: URL
    let writer: VoiceMp4Writer

    init(source: any VoiceAudioSource, encoder: any VoiceEncoder, file: URL, writer: VoiceMp4Writer)
    {
      self.source = source
      self.encoder = encoder
      self.file = file
      self.writer = writer
    }

    /// Undoes an opening that will not record.
    func close() {
      source.release()
      discardParts()
    }

    /// Undoes the start of a recording that never recorded.
    func discardParts() {
      encoder.release()
      writer.closeQuietly()
      try? FileManager.default.removeItem(at: file)
    }
  }

  /// The microphone, started, and the encoder and the file behind the writer; or, holding
  /// nothing, why one did not open.
  private func open() -> Opening {
    let source: (any VoiceAudioSource)?
    do {
      source = try openSource()
    } catch {
      // The type only
      log.warning("Microphone did not open: \(errorTypeName(error))")
      source = nil
    }
    guard let source else { return .failed(.noMicrophone) }

    let encoder: any VoiceEncoder
    do {
      encoder = try newEncoder()
    } catch {
      source.release()
      log.warning("Voice encoder did not open: \(errorTypeName(error))")
      return .failed(.noEncoder)
    }
    var file: URL?
    let opened: Opened
    do {
      try encoder.start(sampleRate: source.sampleRate)
      let created = try newTmpFile()
      file = created
      opened = Opened(
        source: source, encoder: encoder, file: created,
        writer: try VoiceMp4Writer(file: created, sampleRate: source.sampleRate))
    } catch {
      log.warning("Voice encoder did not start: \(errorTypeName(error))")
      encoder.release()
      if let file { try? FileManager.default.removeItem(at: file) }
      source.release()
      return .failed(.noEncoder)
    }

    do {
      try source.start()
    } catch {
      log.warning("Microphone did not start: \(errorTypeName(error))")
      source.release()
      opened.discardParts()
      return .failed(.noMicrophone)
    }
    return .opened(opened)
  }

  /// The recording loop: reads until `stopRequested`, the limit or a failing microphone, then
  /// finalises. It waits while `paused`.
  private func record(
    _ parts: Opened, stopRequested: OSAllocatedUnfairLock<Bool>,
    paused: OSAllocatedUnfairLock<Bool>
  ) -> VoiceRecording? {
    let source = parts.source
    let sampleRate = source.sampleRate
    let maxSamples = Int64(sampleRate) * maxDurationMs / Self.millisPerSecond
    var buffer = [Int16](repeating: 0, count: max(1, sampleRate / VoiceWaveform.windowsPerSecond))
    var waveform = VoiceWaveform(sampleRate: sampleRate)
    var recorded: Int64 = 0
    var emptyReads = 0
    var finalised = false
    let stopped = { stopRequested.withLock { $0 } }
    let isPaused = { paused.withLock { $0 } }
    do {
      do {
        defer {
          // The microphone goes as soon as the recording ends
          source.release()
          buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        }
        while !stopped() && recorded < maxSamples {
          if isPaused() {
            stateCell.value = .paused(elapsedMs: Self.millis(recorded, sampleRate))
            source.stop()
            while isPaused() && !stopped() { Thread.sleep(forTimeInterval: Self.pausePoll) }
            if stopped() { break }
            do {
              try source.start()
            } catch {
              log.warning("Microphone did not restart: \(errorTypeName(error))")
              break
            }
            continue
          }
          let read = source.read(
            into: &buffer, count: Int(min(Int64(buffer.count), maxSamples - recorded)))
          // The microphone failed, or the platform stopped it: what was recorded so far is kept
          if read < 0 { break }
          if read == 0 {
            emptyReads += 1
            if emptyReads >= Self.maxEmptyReads { break }
            continue
          }
          emptyReads = 0
          waveform.add(buffer, count: read)
          try parts.encoder.encode(
            buffer, count: read, presentationTimeUs: Self.micros(recorded, sampleRate),
            sink: parts.writer)
          recorded += Int64(read)
          if !stopped() && !isPaused() {
            stateCell.value = .recording(
              elapsedMs: Self.millis(recorded, sampleRate), level: Self.peak(buffer, count: read))
          }
        }
      }
      try parts.encoder.finish(
        presentationTimeUs: Self.micros(recorded, sampleRate), sink: parts.writer)
      try parts.writer.close()
      finalised = parts.writer.frames > 0 && Self.millis(recorded, sampleRate) >= 1
    } catch {
      // An encoder or writer failure; the type only
      log.warning("Voice note not finalised: \(errorTypeName(error))")
    }
    parts.encoder.release()
    parts.writer.closeQuietly()
    if !finalised { try? FileManager.default.removeItem(at: parts.file) }
    let elapsedMs = Self.millis(recorded, sampleRate)
    if !stopped() { stateCell.value = .ended(elapsedMs: elapsedMs) }
    guard finalised else { return nil }
    return VoiceRecording(file: parts.file, durationMs: elapsedMs, waveform: waveform.bytes())
  }

  private static let pausePoll: TimeInterval = 0.02
  private static let millisPerSecond: Int64 = 1_000
  private static let microsPerSecond: Int64 = 1_000_000

  private static func peak(_ samples: [Int16], count: Int) -> Float {
    var peak = 0
    for index in 0..<count { peak = max(peak, Int(samples[index].magnitude)) }
    return Float(peak) / Float(Int16.max)
  }

  private static func millis(_ samples: Int64, _ sampleRate: Int) -> Int64 {
    samples * millisPerSecond / Int64(sampleRate)
  }

  private static func micros(_ samples: Int64, _ sampleRate: Int) -> Int64 {
    samples * microsPerSecond / Int64(sampleRate)
  }
}
