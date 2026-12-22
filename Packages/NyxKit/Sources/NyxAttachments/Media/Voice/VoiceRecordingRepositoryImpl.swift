import Foundation
import NyxDomain
import NyxFoundation
import os

/// The recording port over `VoiceRecorder` and `VoiceDrafts` (`docs/protocols/attachments.md`, "On
/// the device"): a stopped recording is finalised into a draft at once, and its plaintext deleted
/// whatever becomes of it.
///
/// - **Too short.** A recording under `VoiceRecordingLimits.minDurationMs`, or one with no sample
///   at all, is a tap on the mic: its file is deleted without being encrypted.
/// - **Order.** `start()`, `stop()` and `discard()` run one at a time, in the order they are
///   called: each takes its place in line when it is called, `discard()` before it returns, so a
///   press right after a cancel finds the old recording gone instead of the recorder busy. Android
///   has a `Mutex` with `discard()` launched undispatched for that; here each call waits for the
///   one called before it. A caller cancelled while it waits for its turn gets
///   `CancellationError` once that turn comes, without running.
/// - **The app lock** ends the recording through `VoiceRecorder.discardForLock()` and discards the
///   drafts through `VoiceDrafts.discardAll()` directly; a `stop()` it overlaps comes to `.locked`.
///
/// Nothing about a recording but the failure's kind reaches a log.
public final class VoiceRecordingRepositoryImpl: VoiceRecordingRepository {
  private let currentRecorderState: @Sendable () -> VoiceRecorderState
  private let recorderStates: @Sendable () -> AsyncStream<VoiceRecorderState>
  private let startRecorder: @Sendable () async throws -> RecordingStart
  private let stopRecorder: @Sendable () async throws -> VoiceRecording?
  private let discardRecorder: @Sendable () async throws -> Void
  private let pauseRecorder: @Sendable () async throws -> Void
  private let resumeRecorder: @Sendable () async throws -> Void
  private let finalise: @Sendable (VoiceRecording) async throws -> VoiceDraftResult
  private let log = NyxLog(.attachments)

  /// The call that took its place in line last; each call waits for it before it runs.
  private let last = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  init(
    currentRecorderState: @escaping @Sendable () -> VoiceRecorderState,
    recorderStates: @escaping @Sendable () -> AsyncStream<VoiceRecorderState>,
    startRecorder: @escaping @Sendable () async throws -> RecordingStart,
    stopRecorder: @escaping @Sendable () async throws -> VoiceRecording?,
    discardRecorder: @escaping @Sendable () async throws -> Void,
    pauseRecorder: @escaping @Sendable () async throws -> Void,
    resumeRecorder: @escaping @Sendable () async throws -> Void,
    finalise: @escaping @Sendable (VoiceRecording) async throws -> VoiceDraftResult
  ) {
    self.currentRecorderState = currentRecorderState
    self.recorderStates = recorderStates
    self.startRecorder = startRecorder
    self.stopRecorder = stopRecorder
    self.discardRecorder = discardRecorder
    self.pauseRecorder = pauseRecorder
    self.resumeRecorder = resumeRecorder
    self.finalise = finalise
  }

  public convenience init(recorder: VoiceRecorder, drafts: VoiceDrafts) {
    self.init(
      currentRecorderState: { recorder.state },
      recorderStates: { recorder.states() },
      startRecorder: { try await recorder.start() },
      stopRecorder: { try await recorder.stop() },
      discardRecorder: { try await recorder.discard() },
      pauseRecorder: { try await recorder.pause() },
      resumeRecorder: { try await recorder.resume() },
      finalise: { try await drafts.finalise($0) })
  }

  public var state: AsyncStream<VoiceRecordingState> {
    let states = recorderStates()
    return AsyncStream { continuation in
      let task = Task {
        for await state in states {
          switch state {
          case .idle: continuation.yield(.idle)
          case .recording(let elapsedMs, let level):
            continuation.yield(.recording(elapsedMs: elapsedMs, level: level))
          case .paused(let elapsedMs): continuation.yield(.paused(elapsedMs: elapsedMs))
          case .ended(let elapsedMs): continuation.yield(.ended(elapsedMs: elapsedMs))
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public func start() async throws -> VoiceRecordingStart {
    try await inTurn {
      switch try await self.startRecorder() {
      case .started: .started
      case .busy: .busy
      case .noMicrophone: .noMicrophone
      case .noEncoder: .noEncoder
      }
    }
  }

  public func stop() async throws -> VoiceRecordingResult {
    try await inTurn { try await self.stopInTurn() }
  }

  public func setPaused(_ paused: Bool) async throws {
    try await inTurn { paused ? try await self.pauseRecorder() : try await self.resumeRecorder() }
  }

  public func discard() {
    // In line before this returns, so a start called after it waits for it
    _ = enqueue { try await self.discardRecorder() }
  }

  private func stopInTurn() async throws -> VoiceRecordingResult {
    let elapsedMs: Int64
    switch currentRecorderState() {
    case .idle: return .failed(reason: .notRecording)
    case .recording(let value, _), .paused(let value), .ended(let value): elapsedMs = value
    }
    guard let recording = try await stopRecorder() else {
      return .failed(
        reason: elapsedMs < VoiceRecordingLimits.minDurationMs ? .tooShort : .notPrepared)
    }
    if recording.durationMs < VoiceRecordingLimits.minDurationMs {
      try? FileManager.default.removeItem(at: recording.file)
      return .failed(reason: .tooShort)
    }
    switch try await finalise(recording) {
    case .ready(let draft):
      return .recorded(draft: draft)
    case .failed(let reason):
      // The kind only
      log.warning("Voice note not kept: \(reason.rawValue)")
      return .failed(reason: reason == .locked ? .locked : .notPrepared)
    }
  }

  /// Runs `body` in its turn and hands over what it came to; a cancellation of the caller goes to
  /// `body`.
  private func inTurn<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws
    -> T
  {
    let task = enqueue(body)
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// `body`, in line after every call made before it: it runs once the one before it ended.
  private func enqueue<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) -> Task<
    T, any Error
  > {
    last.withLock { last in
      let previous = last
      let task = Task<T, any Error> {
        await previous?.value
        try Task.checkCancellation()
        return try await body()
      }
      last = Task { _ = await task.result }
      return task
    }
  }
}
