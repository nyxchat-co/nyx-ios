import AVFoundation
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The port of nyx-android's `AudioRecordVoiceSourceTest` against `AudioEngineVoiceSource`
/// (`docs/protocols/attachments.md`, "On the device"): nothing opens without the microphone grant;
/// with it, mono 16-bit PCM at 16 kHz, read as the input hands it over; stopping and releasing are
/// safe in any order and twice. The engine's input is a fake that hands over the buffers a test
/// gives it, so no microphone is needed; one case adds what the converter does to a 48 kHz float
/// input, the format an iPhone's microphone runs at. The iOS cases add the audio session: the
/// input's format is read once it is prepared, as an engine's input node has none before, and an
/// input that is not handed back, or that never starts, lets go of it.
@Suite
struct AudioEngineVoiceSourceTests {
  @Test("should open nothing without the RECORD_AUDIO grant")
  func nothingWithoutTheGrant() throws {
    let format = try Self.pcm16k()
    var built = false

    let source = try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: false)) {
      built = true
      return FakeVoiceInput(format: format)
    }

    #expect(source == nil)
    #expect(!built, "the input is not even made")
  }

  @Test("should record mono 16-bit PCM at 16 kHz with the grant")
  func recordsWithTheGrant() throws {
    // Given - the input hands over a ramp
    let input = FakeVoiceInput(format: try Self.pcm16k())

    // When
    let source = try #require(
      try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) { input })
    try source.start()
    input.deliver(try Self.ramp(count: 800))
    var buffer = [Int16](repeating: 0, count: 800)
    let read = source.read(into: &buffer, count: 800)

    // Then
    #expect(source.sampleRate == 16_000)
    #expect(read == 800)
    #expect(buffer == (0..<800).map { Int16($0) })

    // ...and it stops and goes in any order
    source.stop()
    source.release()
    source.stop()
    source.release()
    #expect(input.stops >= 1)
  }

  @Test("should bring a 48 kHz float input down to 16 kHz, a third of the samples")
  func convertsTheHardwareRate() throws {
    let format = try #require(
      AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let input = FakeVoiceInput(format: format)
    let source = try #require(
      try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) { input })
    try source.start()

    // Half a second, the most the source holds
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
    buffer.frameLength = 24_000
    let channel = try #require(buffer.floatChannelData)
    for index in 0..<24_000 { channel[0][index] = 0.5 }
    input.deliver(buffer)
    source.stop()
    var samples = [Int16](repeating: 0, count: 16_000)
    var total = 0
    while true {
      let read = source.read(into: &samples, count: samples.count)
      if read <= 0 { break }
      total += read
    }

    #expect((7_900...8_000).contains(total), "\(total) samples")
    source.release()
  }

  @Test("should end a read once the input fails, after what it held, and once stopped")
  func endsReads() throws {
    let input = FakeVoiceInput(format: try Self.pcm16k())
    let source = try #require(
      try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) { input })
    try source.start()
    input.deliver(try Self.ramp(count: 10))

    input.fail()

    var buffer = [Int16](repeating: 0, count: 100)
    #expect(source.read(into: &buffer, count: 100) == 10)
    #expect(source.read(into: &buffer, count: 100) < 0)
    source.stop()
    #expect(source.read(into: &buffer, count: 100) == 0)
    source.release()
  }

  @Test("should read the input's format once it is prepared, as the session takes no input before")
  func readsTheFormatOncePrepared() throws {
    // Given - an input with no rate and no channels until it is prepared, as an engine's input
    // node has under a session that takes no input
    let input = FakeVoiceInput(format: try Self.pcm16k(), beforePrepare: AVAudioFormat())

    // When
    let source = try #require(
      try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) { input })

    // Then - prepared once, and it records
    #expect(input.prepares == 1)
    try source.start()
    input.deliver(try Self.ramp(count: 10))
    var buffer = [Int16](repeating: 0, count: 10)
    #expect(source.read(into: &buffer, count: 10) == 10)
    source.release()
  }

  @Test("should hand back nothing, and stop the input, when it has no format once prepared")
  func nothingWithoutAFormat() throws {
    let input = FakeVoiceInput(format: AVAudioFormat())

    let source = try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) {
      input
    }

    #expect(source == nil)
    #expect(input.prepares == 1)
    #expect(input.stops == 1, "the session is let go")
  }

  @Test("should throw what preparing threw, and stop the input")
  func preparingThrows() throws {
    let input = FakeVoiceInput(
      format: try Self.pcm16k(), preparing: TestFailure("Session not activated"))

    #expect(throws: TestFailure("Session not activated")) {
      _ = try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) { input }
    }
    #expect(input.stops == 1)
  }

  @Test("should stop an input that never started once it is released")
  func releaseWithoutStart() throws {
    let input = FakeVoiceInput(format: try Self.pcm16k())
    let source = try #require(
      try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) { input })

    source.release()

    #expect(input.stops == 1, "the session is let go")
  }

  @Test("should convert buffers that come in a format other than the one it opened with")
  func convertsAnotherFormat() throws {
    // Given - opened at 16 kHz, the route then changed: the tap hands over 48 kHz float stereo
    let input = FakeVoiceInput(format: try Self.pcm16k())
    let source = try #require(
      try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) { input })
    try source.start()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))

    // When - half a second, in taps of 100 ms
    for _ in 0..<5 {
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
      buffer.frameLength = 4_800
      let channels = try #require(buffer.floatChannelData)
      for channel in 0..<2 {
        for index in 0..<4_800 { channels[channel][index] = 0.5 }
      }
      input.deliver(buffer)
    }

    // Then - a third of the samples, less what the converter still holds, at half scale
    var samples = [Int16](repeating: 0, count: 16_000)
    let converted = source.read(into: &samples, count: samples.count)
    #expect((7_500...8_000).contains(converted), "\(converted) samples")
    let middle = samples[max(0, converted / 2)]
    #expect(abs(Int(middle) - 16_384) <= 64, "\(middle)")

    // ...and the 16 kHz samples that come next as they are
    input.deliver(try Self.ramp(count: 100))
    var ramp = [Int16](repeating: 0, count: 100)
    #expect(source.read(into: &ramp, count: 100) == 100)
    #expect(ramp == (0..<100).map { Int16($0) })
    source.stop()
    source.release()
  }

  // MARK: - The audio session of the engine's input

  @Test("should not take the session from a call that holds it")
  func refusesWhileACallHoldsTheSession() {
    CallAudioOwnership.set(held: true)
    defer { CallAudioOwnership.set(held: false) }
    let session = FakeAudioSession(category: .playAndRecord, mode: .voiceChat, options: [])
    let input = EngineVoiceInput(session: session)

    #expect(throws: (any Error).self) { try input.prepare() }
    #expect(session.setting == FakeAudioSession.Setting(.playAndRecord, .voiceChat, []))
  }

  @Test("should put the session's category, mode and options back once the input lets go of it")
  func restoresTheSessionCategory() throws {
    // Given - a session set up for playback, as the voice player leaves it
    let session = FakeAudioSession(category: .playback, mode: .spokenAudio, options: .duckOthers)
    let input = EngineVoiceInput(session: session)

    // When - prepared
    try input.prepare()

    // Then - taken for recording, active
    #expect(session.setting == FakeAudioSession.Setting(.record, .default, []))
    #expect(session.isActive)

    // When - prepared again, then stopped twice
    try input.prepare()
    input.stop()
    input.stop()

    // Then - inactive, as playback found it, and taken and given back once
    #expect(!session.isActive)
    #expect(session.setting == FakeAudioSession.Setting(.playback, .spokenAudio, .duckOthers))
    #expect(session.categoriesSet == 2)

    // ...and taken again by the next recording, and given back again
    try input.prepare()
    #expect(session.setting.category == .record)
    input.stop()
    #expect(session.setting == FakeAudioSession.Setting(.playback, .spokenAudio, .duckOthers))
  }

  @Test("should put the session's category back when it does not go active, and throw")
  func restoresTheCategoryWhenActivationFails() throws {
    let session = FakeAudioSession(
      category: .soloAmbient, mode: .default, options: [],
      activating: TestFailure("Session not activated"))
    let input = EngineVoiceInput(session: session)

    #expect(throws: TestFailure("Session not activated")) { try input.prepare() }

    #expect(!session.isActive)
    #expect(session.setting == FakeAudioSession.Setting(.soloAmbient, .default, []))
    // Nothing taken, so nothing to let go of
    input.stop()
    #expect(session.categoriesSet == 2)
  }

  @Test("should put the session's category back when the source does not open over the input")
  func restoresTheCategoryThroughTheSource() throws {
    // Given - the real input's session handling behind an input with no format, so no engine node
    // is read and the source is not handed back
    let session = FakeAudioSession(category: .playback, mode: .moviePlayback, options: [])
    let input = EngineVoiceInput(session: session)

    // When
    let source = try AudioEngineVoiceSource.open(access: FakeMicrophoneAccess(granted: true)) {
      PreparingVoiceInput(input)
    }

    // Then - prepared, then stopped by the source, which put the setting back
    #expect(source == nil)
    #expect(session.categoriesSet == 2)
    #expect(session.setting == FakeAudioSession.Setting(.playback, .moviePlayback, []))
    #expect(!session.isActive)
  }

  private static func pcm16k() throws -> AVAudioFormat {
    try #require(
      AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
  }

  private static func ramp(count: Int) throws -> AVAudioPCMBuffer {
    let buffer = try #require(
      AVAudioPCMBuffer(pcmFormat: try pcm16k(), frameCapacity: AVAudioFrameCount(count)))
    buffer.frameLength = AVAudioFrameCount(count)
    let channel = try #require(buffer.int16ChannelData)
    for index in 0..<count { channel[0][index] = Int16(index) }
    return buffer
  }
}

/// An input that hands over what the test gives it, on the test's thread. Its format is
/// `beforePrepare` until it is prepared, `format` from then on; preparing throws `preparing`.
final class FakeVoiceInput: VoiceAudioInput, @unchecked Sendable {
  private let prepared: AVAudioFormat
  private let unprepared: AVAudioFormat
  private let preparing: (any Error)?
  private let state = OSAllocatedUnfairLock(
    initialState: (
      deliver: (@Sendable (AVAudioPCMBuffer) -> Void)?.none, failed: (@Sendable () -> Void)?.none,
      prepares: 0, stops: 0
    ))

  init(format: AVAudioFormat, beforePrepare: AVAudioFormat? = nil, preparing: (any Error)? = nil) {
    prepared = format
    unprepared = beforePrepare ?? format
    self.preparing = preparing
  }

  var prepares: Int { state.withLock { $0.prepares } }

  var stops: Int { state.withLock { $0.stops } }

  func prepare() throws {
    if let preparing { throw preparing }
    state.withLock { $0.prepares += 1 }
  }

  var format: AVAudioFormat { prepares > 0 ? prepared : unprepared }

  func start(
    deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
    failed: @escaping @Sendable () -> Void
  ) throws {
    state.withLock {
      $0.deliver = deliver
      $0.failed = failed
    }
  }

  func stop() {
    state.withLock { $0.stops += 1 }
  }

  func deliver(_ buffer: AVAudioPCMBuffer) {
    state.withLock { $0.deliver }?(buffer)
  }

  func fail() {
    state.withLock { $0.failed }?()
  }
}

/// An audio session that keeps its category, mode, options and whether it is active, as
/// `AVAudioSession` does; going active throws `activating`.
final class FakeAudioSession: VoiceAudioSession, @unchecked Sendable {
  /// A category, mode and options.
  struct Setting: Equatable {
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode
    let options: AVAudioSession.CategoryOptions

    init(
      _ category: AVAudioSession.Category, _ mode: AVAudioSession.Mode,
      _ options: AVAudioSession.CategoryOptions
    ) {
      self.category = category
      self.mode = mode
      self.options = options
    }
  }

  private let activating: (any Error)?
  private let state: OSAllocatedUnfairLock<(setting: Setting, active: Bool, set: Int)>

  init(
    category: AVAudioSession.Category, mode: AVAudioSession.Mode,
    options: AVAudioSession.CategoryOptions, activating: (any Error)? = nil
  ) {
    self.activating = activating
    state = OSAllocatedUnfairLock(
      initialState: (setting: Setting(category, mode, options), active: false, set: 0))
  }

  var setting: Setting { state.withLock { $0.setting } }

  var isActive: Bool { state.withLock { $0.active } }

  /// How many times the category was set.
  var categoriesSet: Int { state.withLock { $0.set } }

  var category: AVAudioSession.Category { setting.category }

  var mode: AVAudioSession.Mode { setting.mode }

  var categoryOptions: AVAudioSession.CategoryOptions { setting.options }

  func setCategory(
    _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
    options: AVAudioSession.CategoryOptions
  ) throws {
    state.withLock {
      $0.setting = Setting(category, mode, options)
      $0.set += 1
    }
  }

  func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
    if active, let activating { throw activating }
    state.withLock { $0.active = active }
  }
}

/// `EngineVoiceInput`'s session handling with no format to record from: prepared and stopped
/// through the real input, its format one with no rate, so no engine node is touched.
final class PreparingVoiceInput: VoiceAudioInput, @unchecked Sendable {
  private let input: EngineVoiceInput

  init(_ input: EngineVoiceInput) {
    self.input = input
  }

  func prepare() throws { try input.prepare() }

  var format: AVAudioFormat { AVAudioFormat() }

  func start(
    deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
    failed: @escaping @Sendable () -> Void
  ) throws {}

  func stop() { input.stop() }
}
