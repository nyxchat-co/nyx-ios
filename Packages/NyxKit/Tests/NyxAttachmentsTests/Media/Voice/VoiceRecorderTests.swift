import AVFoundation
import Foundation
import NyxBlobCrypto
import NyxFixtures
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The port of nyx-android's `VoiceRecorderTest` (`docs/protocols/attachments.md`, "On the device",
/// the voice row): `VoiceMp4Writer` writes the voice note with every container time zero and no
/// `udta`, `meta` or `uuid` box, which `ContainerMetadataGuard` passes; the recording stops at 30
/// minutes, and whatever stops it, it is finalised. The microphone and the AAC encoder are fakes
/// that hand over fixed samples and fixed frames, and the file is read box by box (`TestMp4`).
///
/// The recording loop runs on a real thread, so these tests wait in real time.
@Suite(.timeLimit(.minutes(2)))
struct VoiceRecorderTests {
  fileprivate static let rate = 16_000
  fileprivate static let wait: Duration = .seconds(60)

  /// AAC-LC, 16 kHz, mono.
  fileprivate static let config: [UInt8] = [0x14, 0x08]
  fileprivate static let frame: [UInt8] = [
    0x21, 0x10, 0x05, 0x00, 0x14, 0x50, 0x01, 0x46, 0xF0, 0x4D, 0x00, 0x07,
  ]

  private let folder = TemporaryFolder("NyxVoiceRecorderTests")
  private let files: TestMediaFiles

  init() {
    files = TestMediaFiles(noBackup: folder.url.appending(path: "no_backup"))
  }

  private var tmpNames: [String] { TestMediaFiles.names(files.tmp) }

  private func recorder(
    _ source: FakeSource?, encoder: FakeEncoder = FakeEncoder(),
    maxDurationMs: Int64 = VoiceRecorder.maxDurationMs
  ) -> VoiceRecorder {
    let files = files
    return VoiceRecorder(
      openSource: { source }, newEncoder: { encoder }, newTmpFile: { try files.newTmpFile() },
      maxDurationMs: maxDurationMs)
  }

  /// `seconds` of a 440 Hz tone at half scale, in reads of 0.1 s.
  private static func tone(_ seconds: Double) -> [[Int16]] {
    let total = Int(Double(rate) * seconds)
    let step = 2 * Double.pi * 440 / Double(rate)
    return stride(from: 0, to: total, by: rate / 10).map { start in
      (0..<min(rate / 10, total - start)).map { index -> Int16 in
        let phase = step * Double(start + index)
        return Int16(16_384 * sin(phase))
      }
    }
  }

  @discardableResult
  private func waitFor(
    _ recorder: VoiceRecorder, _ condition: @escaping (VoiceRecorderState) -> Bool
  ) async -> VoiceRecorderState {
    #expect(await waitUntil(timeout: Self.wait) { condition(recorder.state) }, "state reached")
    return recorder.state
  }

  private func recordedFor(_ recorder: VoiceRecorder, _ ms: Int64) async {
    await waitFor(recorder) {
      if case .recording(let elapsedMs, _) = $0 { return elapsedMs >= ms }
      return false
    }
  }

  private static func isEnded(_ state: VoiceRecorderState) -> Bool {
    if case .ended = state { return true }
    return false
  }

  private func check(_ bytes: [UInt8]) throws -> GuardResult {
    let file = folder.url.appending(path: "\(UUID().uuidString).mp4")
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    try Data(bytes).write(to: file)
    return ContainerMetadataGuard.checkMp4(fileAt: file)
  }

  private static func bytes(_ file: URL) throws -> [UInt8] { [UInt8](try Data(contentsOf: file)) }

  // MARK: - The file

  @Test(
    "should write an MP4 with every container time zero and no udta, meta or uuid, which the guard passes"
  )
  func timesZeroNoMetadata() async throws {
    // Given - two seconds, then a microphone that waits for the stop
    let source = FakeSource(Self.tone(2.0), tail: .waitForStop)
    let recorder = recorder(source)
    #expect(try await recorder.start() == .started)
    await recordedFor(recorder, 2_000)

    // When
    let recording = try #require(try await recorder.stop(), "no recording")

    // Then - the times of the movie, the track and its media are all zero
    let bytes = try Self.bytes(recording.file)
    #expect(TestMp4.times(bytes, "mvhd") == [[0, 0]])
    #expect(TestMp4.times(bytes, "tkhd") == [[0, 0]])
    #expect(TestMp4.times(bytes, "mdhd") == [[0, 0]])
    let types = TestMp4.boxes(bytes).map(\.type)
    #expect(!types.contains { $0 == "udta" || $0 == "meta" || $0 == "uuid" }, "\(types)")
    #expect(types.contains("mp4a") && types.contains("esds"), "the AAC track is there: \(types)")
    #expect(ContainerMetadataGuard.checkMp4(fileAt: recording.file) == .clean)

    // ...and the recording says what was recorded, in tmp/
    #expect(recording.durationMs == 2_000)
    #expect(recording.waveform.count == 40)
    #expect(
      recording.file.deletingLastPathComponent().standardizedFileURL
        == files.tmp.standardizedFileURL)
    #expect(recorder.state == .idle)
    #expect(source.released == 1)
  }

  @Test("should leave no free space reserved for the moov")
  func noFreeSpace() async throws {
    // Given
    let recorder = recorder(FakeSource(Self.tone(1.0), tail: .waitForStop))
    _ = try await recorder.start()
    await recordedFor(recorder, 1_000)

    // When
    let recording = try #require(try await recorder.stop(), "no recording")

    // Then - a second at 32 kbit/s is a few kilobytes, not the 400 kB a streamable layout reserves
    let bytes = try Self.bytes(recording.file)
    #expect(bytes.count < 16 * 1_024, "\(bytes.count) bytes")
    #expect(TestMp4.topLevel(bytes).filter { $0 != "free" } == ["ftyp", "mdat", "moov"])
  }

  @Test(
    "should give the guard a file that it refuses once a time is set or a udta or meta box is added"
  )
  func guardRefusesChanges() async throws {
    // Given - a real recording
    let recorder = recorder(FakeSource(Self.tone(0.5), tail: .waitForStop))
    _ = try await recorder.start()
    await recordedFor(recorder, 500)
    let bytes = try Self.bytes(try #require(try await recorder.stop(), "no recording").file)
    let udta = TestMp4.container("udta", TestMp4.box("©xyz", Array("+48.8577+002.2950/".utf8)))
    let meta = TestMp4.fullBox(
      "meta", 0, TestMp4.fullBox("hdlr", 0, [UInt8](repeating: 0, count: 20)))

    // When / Then
    #expect(
      try check(TestMp4.withCreationTime(bytes, "mvhd", 3_800_000_000))
        == .rejected(found: "mvhd time"))
    #expect(
      try check(TestMp4.withModificationTime(bytes, "tkhd", 1)) == .rejected(found: "tkhd time"))
    #expect(try check(TestMp4.withCreationTime(bytes, "mdhd", 42)) == .rejected(found: "mdhd time"))
    #expect(try check(TestMp4.insertInto(bytes, "moov", udta)) == .rejected(found: "udta"))
    #expect(try check(TestMp4.insertInto(bytes, "moov/trak", meta)) == .rejected(found: "meta"))
    #expect(try check(Array(bytes.dropLast())) != .clean)
  }

  /// Android shows this with Media3's `Mp4Muxer` left to its defaults; the iOS muxer that would
  /// stand in for `VoiceMp4Writer` is `AVAssetWriter`, which `AVAudioRecorder` writes through.
  @Test(
    "should show why the timestamp entry is there - a muxer left to its defaults stamps the clock")
  func defaultMuxerStampsTheClock() async throws {
    // Given - AVAssetWriter with no metadata of ours, half a second of AAC
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let file = folder.url.appending(path: "defaults.m4a")
    try await TestMedia.write(file, frames: 0, audioSeconds: 0.5)

    // When / Then - mvhd carries the time it was written, which the guard refuses
    let times = try #require(TestMp4.times(try Self.bytes(file), "mvhd").first)
    #expect(times[0] > 0 && times[1] > 0)
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .rejected(found: "mvhd time"))
  }

  // MARK: - Stopping

  @Test("should stop by itself at 30 minutes and finalise the note")
  func stopsAt30Minutes() async throws {
    // Given - a microphone that never runs dry
    let source = FakeSource([], tail: .endless)
    let encoder = FakeEncoder()
    let recorder = recorder(source, encoder: encoder)
    _ = try await recorder.start()

    // When
    await waitFor(recorder, Self.isEnded)
    let recording = try #require(try await recorder.stop(), "no recording")

    // Then - exactly 30 minutes of samples, and a file the guard passes
    #expect(encoder.received == Int64(Self.rate) * 1_800)
    #expect(recording.durationMs == 1_800_000)
    #expect(recording.waveform.count == 100)
    #expect(ContainerMetadataGuard.checkMp4(fileAt: recording.file) == .clean)
    #expect(encoder.finished)
    #expect(source.released == 1)
  }

  @Test("should report the end of a recording that stopped by itself before stop is called")
  func reportsTheEnd() async throws {
    // Given - a limit of one second, for a short test
    let recorder = recorder(FakeSource([], tail: .endless), maxDurationMs: 1_000)
    _ = try await recorder.start()

    // When
    let ended = await waitFor(recorder, Self.isEnded)

    // Then
    #expect(ended == .ended(elapsedMs: 1_000))
    #expect(try #require(try await recorder.stop(), "no recording").durationMs == 1_000)
    #expect(recorder.state == .idle)
  }

  @Test("should finalise what was recorded when the microphone fails")
  func finalisesWhenTheMicrophoneFails() async throws {
    // Given - one second, then the microphone reports an error
    let source = FakeSource(Self.tone(1.0), tail: .fail)
    let recorder = recorder(source)
    _ = try await recorder.start()

    // When
    await waitFor(recorder, Self.isEnded)
    let recording = try #require(try await recorder.stop(), "no recording")

    // Then
    #expect(recording.durationMs == 1_000)
    #expect(ContainerMetadataGuard.checkMp4(fileAt: recording.file) == .clean)
    #expect(source.released == 1)
  }

  @Test("should finalise what was recorded when the microphone keeps reading nothing")
  func finalisesWhenTheMicrophoneReadsNothing() async throws {
    // Given - half a second, then a microphone that hands over nothing, without a stop
    let source = FakeSource(Self.tone(0.5), tail: .empty)
    let recorder = recorder(source)
    _ = try await recorder.start()

    // When - it ends by itself rather than spinning
    await waitFor(recorder, Self.isEnded)
    let recording = try #require(try await recorder.stop(), "no recording")

    // Then
    #expect(recording.durationMs == 500)
    #expect(source.released == 1)
  }

  @Test("should finalise a short recording the moment stop comes")
  func finalisesAShortRecording() async throws {
    // Given - a tenth of a second
    let recorder = recorder(FakeSource(Self.tone(0.1), tail: .waitForStop))
    _ = try await recorder.start()
    await recordedFor(recorder, 100)

    // When
    let recording = try #require(try await recorder.stop(), "no recording")

    // Then - two windows of waveform, and less than one AAC frame of samples still makes a file
    #expect(recording.durationMs == 100)
    #expect(recording.waveform.count == 2)
    #expect(ContainerMetadataGuard.checkMp4(fileAt: recording.file) == .clean)
  }

  @Test("should leave nothing when stop comes before any sample")
  func nothingBeforeAnySample() async throws {
    // Given
    let source = FakeSource([], tail: .waitForStop)
    let recorder = recorder(source)
    _ = try await recorder.start()

    // When
    let recording = try await recorder.stop()

    // Then
    #expect(recording == nil)
    #expect(tmpNames.isEmpty)
    #expect(source.released == 1)
  }

  @Test("should leave nothing when the encoder fails")
  func nothingWhenTheEncoderFails() async throws {
    // Given
    let source = FakeSource(Self.tone(1.0), tail: .waitForStop)
    let encoder = FakeEncoder(failAfterSamples: Int64(Self.rate / 2))
    let recorder = recorder(source, encoder: encoder)
    _ = try await recorder.start()

    // When
    await waitFor(recorder, Self.isEnded)
    let recording = try await recorder.stop()

    // Then - the microphone and the encoder are released, the file is gone
    #expect(recording == nil)
    #expect(tmpNames.isEmpty)
    #expect(source.released == 1)
    #expect(encoder.releases == 1)
  }

  @Test(
    "should delete the finalised file when the caller of stop is gone before it is handed over")
  func deletesWhenTheCallerIsGone() async throws {
    // Given - an encoder whose end of stream takes a while
    let finishing = DispatchSemaphore(value: 0)
    let encoder = FakeEncoder(finishGate: finishing)
    let recorder = recorder(FakeSource(Self.tone(0.5), tail: .waitForStop), encoder: encoder)
    _ = try await recorder.start()
    await recordedFor(recorder, 500)
    let stopping = Task { try await recorder.stop() }

    // When - the caller is cancelled while the note is being finalised
    #expect(await waitUntil(timeout: Self.wait) { encoder.finishing })
    stopping.cancel()
    finishing.signal()

    // Then - nobody takes the plaintext, so it goes; the file and the state are let go on the
    // recorder's own thread, so wait for both
    #expect(
      await waitUntil(timeout: Self.wait) { tmpNames.isEmpty && recorder.state == .idle })
    #expect(tmpNames.isEmpty)
    #expect(recorder.state == .idle)
    await #expect(throws: CancellationError.self) { try await stopping.value }
  }

  // MARK: - The app lock

  @Test(
    "should end a recording and delete its file at the lock, the microphone stopped before the first suspension"
  )
  func endsAtTheLock() async throws {
    // Given - a recording under way
    let source = FakeSource(Self.tone(0.5), tail: .waitForStop)
    let recorder = recorder(source)
    _ = try await recorder.start()
    await recordedFor(recorder, 500)
    #expect(tmpNames.count == 1)

    // When - the lock, which must not suspend
    let discarding = recorder.discardForLock()
    #expect(source.stops > 0, "the microphone was told to stop at once")
    await discarding.value

    // Then - nothing is left, and the microphone is released
    #expect(tmpNames.isEmpty)
    #expect(source.released == 1)
    #expect(recorder.state == .idle)
    #expect(try await recorder.stop() == nil, "nothing to hand over afterwards")
  }

  @Test("should delete a recording that ended by itself at the lock")
  func deletesAnEndedRecordingAtTheLock() async throws {
    // Given - the microphone failed, so the note is finalised and waits for stop
    let recorder = recorder(FakeSource(Self.tone(0.5), tail: .fail))
    _ = try await recorder.start()
    await waitFor(recorder, Self.isEnded)
    #expect(tmpNames.count == 1)

    // When
    try await recorder.discard()

    // Then
    #expect(tmpNames.isEmpty)
    #expect(recorder.state == .idle)
  }

  @Test("should do nothing at the lock with no recording")
  func nothingAtTheLockWithNoRecording() async throws {
    let recorder = recorder(FakeSource([], tail: .waitForStop))

    try await recorder.discard()
    await recorder.discardForLock().value

    #expect(recorder.state == .idle)
    #expect(tmpNames.isEmpty)
  }

  // MARK: - Starting

  @Test("should refuse a second recording while one runs")
  func refusesASecondRecording() async throws {
    let recorder = recorder(FakeSource([], tail: .waitForStop))
    _ = try await recorder.start()

    #expect(try await recorder.start() == .busy)
    #expect(try await recorder.stop() == nil, "nothing was recorded")
  }

  @Test("should start nothing without a microphone")
  func nothingWithoutAMicrophone() async throws {
    let recorder = recorder(nil)

    #expect(try await recorder.start() == .noMicrophone)
    #expect(recorder.state == .idle)
    #expect(try await recorder.stop() == nil)
  }

  @Test(
    "should release the microphone when the caller of start is cancelled while it opens, on a dispatcher of its own"
  )
  func releasesWhenStartIsCancelled() async throws {
    // Given - a caller cancelled while the microphone opens, off the caller
    let source = FakeSource([], tail: .waitForStop)
    let starting = OSAllocatedUnfairLock<Task<RecordingStart, any Error>?>(initialState: nil)
    let files = files
    let recorder = VoiceRecorder(
      openSource: {
        while starting.withLock({ $0 }) == nil { usleep(1_000) }
        starting.withLock { $0 }?.cancel()
        return source
      },
      newEncoder: { FakeEncoder() }, newTmpFile: { try files.newTmpFile() })

    // When
    let task = Task { try await recorder.start() }
    starting.withLock { $0 = task }
    let result = await task.result

    // Then - the opened microphone, encoder and file are let go, and nothing is left to stop
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(source.started, "the microphone was opened")
    #expect(source.released == 1)
    #expect(tmpNames.isEmpty)
    #expect(recorder.state == .idle)
    #expect(try await recorder.stop() == nil, "nothing to hand over")
  }

  @Test("should release the microphone and keep no file when the encoder does not start")
  func releasesWhenTheEncoderDoesNotStart() async throws {
    // Given
    let source = FakeSource([], tail: .waitForStop)
    let recorder = recorder(source, encoder: FakeEncoder(failToStart: true))

    // When / Then
    #expect(try await recorder.start() == .noEncoder)
    #expect(!source.started)
    #expect(source.released == 1)
    #expect(tmpNames.isEmpty)
  }

  @Test("should record one note across a pause, with the time paused left out of it")
  func pausesIntoOneNote() async throws {
    // Given - half a second recorded, the microphone then waiting for the next samples
    let source = FakeSource(Self.tone(0.5), tail: .waitForStop)
    let encoder = FakeEncoder()
    let recorder = recorder(source, encoder: encoder)
    _ = try await recorder.start()
    await recordedFor(recorder, 500)

    // When paused: a read that returns nothing lets the loop see it
    try await recorder.pause()
    source.feed([[]])
    await waitFor(recorder) { $0 == .paused(elapsedMs: 500) }
    #expect(source.stops == 1)

    // ...and resumed, with 0.3 s more to record
    source.feed(Self.tone(0.3))
    try await recorder.resume()
    await recordedFor(recorder, 800)
    let recording = try #require(try await recorder.stop(), "no recording")

    // Then - one microphone restarted, and a file as long as what was recorded
    #expect(source.starts == 2)
    #expect(recording.durationMs == 800)
    #expect(encoder.received == 12_800)
    #expect(ContainerMetadataGuard.checkMp4(fileAt: recording.file) == .clean)
  }

  @Test("should record again after a stop")
  func recordsAgain() async throws {
    // Given - two microphones, one per recording
    let sources = OSAllocatedUnfairLock(initialState: [
      FakeSource(Self.tone(0.2), tail: .waitForStop),
      FakeSource(Self.tone(0.3), tail: .waitForStop),
    ])
    let files = files
    let recorder = VoiceRecorder(
      openSource: { sources.withLock { $0.removeFirst() } }, newEncoder: { FakeEncoder() },
      newTmpFile: { try files.newTmpFile() })

    // When
    _ = try await recorder.start()
    await recordedFor(recorder, 200)
    let first = try #require(try await recorder.stop(), "no recording")
    _ = try await recorder.start()
    await recordedFor(recorder, 300)
    let second = try #require(try await recorder.stop(), "no recording")

    // Then - two files
    #expect(first.durationMs == 200)
    #expect(second.durationMs == 300)
    #expect(first.file != second.file)
    #expect(FileManager.default.fileExists(atPath: first.file.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: second.file.path(percentEncoded: false)))
  }
}

/// PCM from `chunks`, each once, then `tail`.
///
/// `@unchecked Sendable`: every field is behind `condition`.
private final class FakeSource: VoiceAudioSource, @unchecked Sendable {
  enum Tail {
    /// Blocks until `stop()`, then reads nothing.
    case waitForStop
    /// Reports an error.
    case fail
    /// Reads nothing, at once, as a microphone the platform stopped does.
    case empty
    /// Never runs dry.
    case endless
  }

  let sampleRate: Int
  private let tail: Tail
  private let condition = NSCondition()
  private var chunks: [[Int16]]
  private var stopped = false
  private var startCount = 0
  private var releasedCount = 0
  private var stopCount = 0

  init(_ chunks: [[Int16]], tail: Tail, sampleRate: Int = VoiceRecorderTests.rate) {
    self.chunks = chunks
    self.tail = tail
    self.sampleRate = sampleRate
  }

  var started: Bool { starts > 0 }
  var starts: Int { locked { startCount } }
  var released: Int { locked { releasedCount } }
  var stops: Int { locked { stopCount } }

  func start() throws {
    locked {
      startCount += 1
      stopped = false
    }
  }

  /// More samples to read; an empty chunk wakes a read that waits, with nothing.
  func feed(_ more: [[Int16]]) {
    locked { chunks.append(contentsOf: more) }
    condition.broadcast()
  }

  func read(into buffer: inout [Int16], count: Int) -> Int {
    condition.lock()
    defer { condition.unlock() }
    if tail == .waitForStop {
      let deadline = Date(timeIntervalSinceNow: 60)
      while chunks.isEmpty && !stopped && condition.wait(until: deadline) {}
    }
    if !chunks.isEmpty {
      let chunk = chunks.removeFirst()
      let taken = min(count, chunk.count)
      buffer.replaceSubrange(0..<taken, with: chunk[0..<taken])
      if taken < chunk.count { chunks.insert(Array(chunk[taken...]), at: 0) }
      return taken
    }
    switch tail {
    case .waitForStop: return 0
    case .fail: return -3
    case .empty: return 0
    case .endless:
      for index in 0..<count { buffer[index] = 8_000 }
      return count
    }
  }

  func stop() {
    locked {
      stopCount += 1
      stopped = true
    }
    condition.broadcast()
  }

  func release() {
    locked {
      releasedCount += 1
      stopped = true
    }
    condition.broadcast()
  }

  private func locked<T>(_ body: () -> T) -> T {
    condition.lock()
    defer { condition.unlock() }
    return body()
  }
}

/// One `config`, then one `frame` for each 1 024 samples, the last one short.
///
/// `@unchecked Sendable`: the recorder calls it from its one thread; the counters the test reads
/// are behind `state`.
private final class FakeEncoder: VoiceEncoder, @unchecked Sendable {
  private let failToStart: Bool
  private let failAfterSamples: Int64
  private let finishGate: DispatchSemaphore?
  private let state = OSAllocatedUnfairLock(
    initialState: (received: Int64(0), releases: 0, finishing: false, finished: false))
  private var sampleRate = 0
  private var pending = 0
  private var frames: Int64 = 0

  init(
    failToStart: Bool = false, failAfterSamples: Int64 = .max, finishGate: DispatchSemaphore? = nil
  ) {
    self.failToStart = failToStart
    self.failAfterSamples = failAfterSamples
    self.finishGate = finishGate
  }

  var received: Int64 { state.withLock { $0.received } }
  var releases: Int { state.withLock { $0.releases } }
  var finishing: Bool { state.withLock { $0.finishing } }
  var finished: Bool { state.withLock { $0.finished } }

  func start(sampleRate: Int) throws {
    if failToStart { throw TestFailure("No AAC encoder") }
    self.sampleRate = sampleRate
  }

  func encode(_ samples: [Int16], count: Int, presentationTimeUs: Int64, sink: any EncodedAudioSink)
    throws
  {
    let received = self.received
    if received + Int64(count) > failAfterSamples { throw TestFailure("Codec failed") }
    if received == 0 { try sink.onConfig(VoiceRecorderTests.config) }
    state.withLock { $0.received += Int64(count) }
    pending += count
    while pending >= 1_024 {
      try frame(sink)
      pending -= 1_024
    }
  }

  func finish(presentationTimeUs: Int64, sink: any EncodedAudioSink) throws {
    state.withLock { $0.finishing = true }
    _ = finishGate?.wait(timeout: .now() + 60)
    if pending > 0 { try frame(sink) }
    state.withLock { $0.finished = true }
  }

  func release() {
    state.withLock { $0.releases += 1 }
  }

  private func frame(_ sink: any EncodedAudioSink) throws {
    try VoiceRecorderTests.frame.withUnsafeBytes {
      try sink.onFrame($0, presentationTimeUs: frames * 1_024 * 1_000_000 / Int64(sampleRate))
    }
    frames += 1
  }
}
