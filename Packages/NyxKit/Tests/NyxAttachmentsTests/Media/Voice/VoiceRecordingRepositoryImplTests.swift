import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The port of nyx-android's `VoiceRecordingRepositoryImplTest`: the recording port over the
/// recorder and the drafts (`docs/protocols/attachments.md`, "On the device"): the recorder's
/// starts and states come through as the domain's, a stopped recording is finalised into a draft,
/// one too short is deleted unencrypted, a finalise that fails or meets the lock keeps nothing, and
/// a discard called before a start is done before that start.
@Suite(.timeLimit(.minutes(1)))
struct VoiceRecordingRepositoryImplTests {
  private let folder = TemporaryFolder("NyxVoiceRecordingRepositoryTests")
  private let recorderState = StateCell<VoiceRecorderState>(.idle)
  private let world = World()

  private func repository() -> VoiceRecordingRepositoryImpl {
    let recorderState = recorderState
    let world = world
    return VoiceRecordingRepositoryImpl(
      currentRecorderState: { recorderState.value },
      recorderStates: { recorderState.observe() },
      startRecorder: {
        world.timeline.record("start")
        return world.startResult
      },
      stopRecorder: {
        world.timeline.record("stop")
        return world.stopResult
      },
      discardRecorder: {
        try await world.discardGate.wait()
        world.timeline.record("discard")
      },
      pauseRecorder: { world.timeline.record("pause") },
      resumeRecorder: { world.timeline.record("resume") },
      finalise: { recording in
        world.finalised(recording)
        return world.finaliseResult(recording)
      })
  }

  private func recording(durationMs: Int64) throws -> VoiceRecording {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let file = folder.url.appending(path: "note.m4a")
    try Data(count: 64).write(to: file)
    return VoiceRecording(file: file, durationMs: durationMs, waveform: [4, 80])
  }

  private func draft(durationMs: Int64) -> VoiceDraft {
    VoiceDraft(
      localFile: "a.nyxb", file: folder.url.appending(path: "a.nyxb"),
      key: SecretBytes(copying: [UInt8](repeating: 0, count: 32)), size: 64, paddedSize: 64,
      digest: Data(count: 32), durationMs: durationMs, waveform: [4, 80])
  }

  private static func failure(_ result: VoiceRecordingResult) -> VoiceRecordingFailure? {
    if case .failed(let reason) = result { return reason }
    return nil
  }

  private static func first(_ stream: AsyncStream<VoiceRecordingState>) async
    -> VoiceRecordingState?
  {
    for await state in stream { return state }
    return nil
  }

  @Test("should report the recorder's start and state in the domain's terms")
  func domainTerms() async throws {
    let repository = repository()

    #expect(try await repository.start() == .started)
    world.startResult = .busy
    #expect(try await repository.start() == .busy)
    world.startResult = .noMicrophone
    #expect(try await repository.start() == .noMicrophone)
    world.startResult = .noEncoder
    #expect(try await repository.start() == .noEncoder)

    recorderState.value = .recording(elapsedMs: 1_250)
    #expect(await Self.first(repository.state) == .recording(elapsedMs: 1_250))
    recorderState.value = .recording(elapsedMs: 2_000, level: 0.5)
    #expect(await Self.first(repository.state) == .recording(elapsedMs: 2_000, level: 0.5))
    recorderState.value = .paused(elapsedMs: 2_000)
    #expect(await Self.first(repository.state) == .paused(elapsedMs: 2_000))
    recorderState.value = .ended(elapsedMs: 1_800_000)
    #expect(await Self.first(repository.state) == .ended(elapsedMs: 1_800_000))
    recorderState.value = .idle
    #expect(await Self.first(repository.state) == .idle)
  }

  @Test("should pause and resume the recorder in the order they are called")
  func pausesAndResumes() async throws {
    let repository = repository()

    try await repository.setPaused(true)
    try await repository.setPaused(false)

    #expect(world.timeline.events == ["pause", "resume"])
  }

  @Test("should finalise a stopped recording into the draft it hands over")
  func finalisesIntoTheDraft() async throws {
    // Given
    let note = try recording(durationMs: 4_200)
    let ready = draft(durationMs: 4_200)
    recorderState.value = .recording(elapsedMs: 4_200)
    world.stopResult = note
    world.finaliseResult = { _ in .ready(ready) }

    // When
    let result = try await repository().stop()

    // Then
    guard case .recorded(let draft) = result else {
      Issue.record("\(result)")
      return
    }
    #expect(draft === ready)
    #expect(world.finalisedFiles == [note.file])
  }

  @Test("should delete a recording under a second without encrypting it")
  func deletesUnderASecond() async throws {
    let note = try recording(durationMs: 640)
    recorderState.value = .recording(elapsedMs: 640)
    world.stopResult = note

    let result = try await repository().stop()

    #expect(Self.failure(result) == .tooShort)
    #expect(!FileManager.default.fileExists(atPath: note.file.path(percentEncoded: false)))
    #expect(world.finalisedFiles.isEmpty)
  }

  @Test(
    "should call a recording that left no file too short when it was short, and not prepared when it was not"
  )
  func noFile() async throws {
    let repository = repository()
    world.stopResult = nil

    recorderState.value = .recording(elapsedMs: 0)
    #expect(Self.failure(try await repository.stop()) == .tooShort)

    recorderState.value = .ended(elapsedMs: 12_000)
    #expect(Self.failure(try await repository.stop()) == .notPrepared)
  }

  @Test("should stop nothing while the recorder is idle")
  func nothingWhileIdle() async throws {
    #expect(Self.failure(try await repository().stop()) == .notRecording)
    #expect(!world.timeline.events.contains("stop"))
  }

  @Test("should keep nothing when the finalise fails or meets the lock")
  func nothingWhenTheFinaliseFails() async throws {
    let repository = repository()
    recorderState.value = .recording(elapsedMs: 5_000)

    world.stopResult = try recording(durationMs: 5_000)
    world.finaliseResult = { _ in .failed(.guardRejected) }
    #expect(Self.failure(try await repository.stop()) == .notPrepared)

    world.stopResult = try recording(durationMs: 5_000)
    world.finaliseResult = { _ in .failed(.storage) }
    #expect(Self.failure(try await repository.stop()) == .notPrepared)

    world.stopResult = try recording(durationMs: 5_000)
    world.finaliseResult = { _ in .failed(.locked) }
    #expect(Self.failure(try await repository.stop()) == .locked)
  }

  @Test("should finish a discard before a start called after it")
  func discardBeforeStart() async throws {
    // Given - a discard that takes its time
    let repository = repository()
    let gate = TestGate()
    world.discardGate = gate

    // When - discarded, then pressed again at once
    repository.discard()
    let started = Task { try await repository.start() }
    try await Task.sleep(for: .milliseconds(50))

    // Then - the start waits for the discard
    #expect(world.timeline.events.isEmpty)
    gate.open()
    #expect(try await started.value == .started)
    #expect(world.timeline.events == ["discard", "start"])
  }

  /// What the fakes answer and record.
  ///
  /// `@unchecked Sendable`: every field is behind `lock`.
  private final class World: @unchecked Sendable {
    let timeline = Timeline()
    private let lock = NSLock()
    private var start = RecordingStart.started
    private var stop: VoiceRecording?
    private var finalise: @Sendable (VoiceRecording) -> VoiceDraftResult = { _ in
      Issue.record("not finalised")
      return .failed(.storage)
    }
    private var files: [URL] = []
    private var gate: TestGate = {
      let gate = TestGate()
      gate.open()
      return gate
    }()

    var startResult: RecordingStart {
      get { lock.withLock { start } }
      set { lock.withLock { start = newValue } }
    }

    var stopResult: VoiceRecording? {
      get { lock.withLock { stop } }
      set { lock.withLock { stop = newValue } }
    }

    var finaliseResult: @Sendable (VoiceRecording) -> VoiceDraftResult {
      get { lock.withLock { finalise } }
      set { lock.withLock { finalise = newValue } }
    }

    /// Opened to let a discard of the recorder finish; open already unless a test holds it.
    var discardGate: TestGate {
      get { lock.withLock { gate } }
      set { lock.withLock { gate = newValue } }
    }

    var finalisedFiles: [URL] { lock.withLock { files } }

    func finalised(_ recording: VoiceRecording) {
      lock.withLock { files.append(recording.file) }
    }
  }
}
