import AVFoundation
import Foundation
import NyxDomain
import NyxFoundation

/// The microphone of a voice note (`docs/protocols/attachments.md`, "On the device"): mono 16-bit
/// PCM at `sampleRate`. `AudioEngineVoiceSource` outside tests. The port of nyx-android's
/// `VoiceAudioSource`.
///
/// The recording loop calls `start()`, `read(into:count:)` and `release()` from its own thread;
/// `stop()` comes from the thread that stops the recording, while a read may be blocked.
public protocol VoiceAudioSource: AnyObject, Sendable {
  /// Samples per second.
  var sampleRate: Int { get }

  /// Starts recording, or records again after `stop()` while a pause lasts.
  ///
  /// - Throws: when the microphone does not start.
  func start() throws

  /// Blocks until samples arrive, then puts up to `count` of them at the start of `buffer`.
  ///
  /// - Returns: how many it put there; 0 once `stop()` was called with nothing left; below 0 when
  ///   the microphone failed.
  func read(into buffer: inout [Int16], count: Int) -> Int

  /// Stops recording, which lets a blocked read return. Safe at any time, also after `release()`.
  func stop()

  /// Frees the microphone. Safe to call twice.
  func release()
}

/// Whether the app may record from the microphone, and the one place that asks the user: the
/// iOS side of Android's `RECORD_AUDIO` grant. A recorder checks `isGranted` when it opens the
/// microphone and never asks; the screen that offers the mic calls `request()`.
public protocol MicrophoneAccess: Sendable {
  /// Whether the user granted the microphone.
  var isGranted: Bool { get }

  /// Asks the user when they have not answered yet, and returns whether it is granted.
  func request() async -> Bool
}

/// `MicrophoneAccess` over `AVAudioApplication`'s record permission.
public struct SystemMicrophoneAccess: MicrophoneAccess {
  public init() {}

  public var isGranted: Bool {
    AVAudioApplication.shared.recordPermission == .granted
  }

  public func request() async -> Bool {
    guard AVAudioApplication.shared.recordPermission == .undetermined else { return isGranted }
    return await OwnSystemUIPresence.shared.during {
      await AVAudioApplication.requestRecordPermission()
    }
  }
}

/// What `AudioEngineVoiceSource` records from: the microphone's input node of an `AVAudioEngine`
/// outside tests (`EngineVoiceInput`), and buffers a test hands over inside them.
protocol VoiceAudioInput: AnyObject, Sendable {
  /// Readies the input to record, which gives `format` the microphone's rate and channels; for
  /// `EngineVoiceInput`, the audio session in the record category, active. `stop()` lets go of it.
  ///
  /// - Throws: when it cannot.
  func prepare() throws

  /// The format the buffers come in once `prepare()` returned. Before, it may have no rate and no
  /// channels, as an engine's input node has while the session takes no input.
  var format: AVAudioFormat { get }

  /// Starts handing buffers to `deliver`, on a thread of the input's own, until `stop()`;
  /// `failed` once the input stops by itself (an interruption, a route or configuration change).
  ///
  /// - Throws: when it does not start.
  func start(
    deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
    failed: @escaping @Sendable () -> Void
  ) throws

  /// Stops it, and lets go of what `prepare()` took. Safe at any time and twice.
  func stop()
}

/// `VoiceAudioSource` over an `AVAudioEngine` input: what the input hands over is converted to
/// mono 16-bit PCM at 16 kHz (`AVAudioConverter`), whatever rate the hardware runs at, and held
/// until it is read. The port of nyx-android's `AudioRecordVoiceSource`, which records at 16 kHz
/// where the device takes it and at 44.1 kHz otherwise; the converter takes every input rate, so
/// this always gives 16 kHz.
///
/// Up to half a second is held, as `AudioRecord`'s buffer holds, so a slow read loses nothing;
/// beyond that the newest samples are dropped, as an `AudioRecord` overrun drops them. An input
/// that stops by itself makes a read return -1 once what was held is read, as a failing
/// `AudioRecord` does. `stop()` and `release()` may come from any thread, in any order and twice.
///
/// The converter is made for the format the input reports once it is prepared, and made again for
/// a buffer that comes in another one, as the hardware's rate or channels can change before the
/// recording starts (a route change).
///
/// `@unchecked Sendable`: every mutable member but the converter is read and written under
/// `condition`, and the converter only on the input's thread, one buffer at a time.
final class AudioEngineVoiceSource: VoiceAudioSource, @unchecked Sendable {
  /// The rate every recording comes in.
  static let rate = 16_000

  let sampleRate = AudioEngineVoiceSource.rate

  private let input: any VoiceAudioInput
  private var converter: AVAudioConverter
  private let outputFormat: AVAudioFormat
  private let capacity: Int
  private let condition = NSCondition()
  private var held: [Int16] = []
  private var stopped = false
  private var failed = false
  private var released = false

  private init(input: any VoiceAudioInput, converter: AVAudioConverter, outputFormat: AVAudioFormat)
  {
    self.input = input
    self.converter = converter
    self.outputFormat = outputFormat
    capacity = AudioEngineVoiceSource.rate / 2
  }

  /// The microphone, or nil without the grant, or when its input, prepared, has no format to
  /// record from. Its format is read once it is prepared, and an input that is not handed back is
  /// stopped, so it lets go of what preparing took.
  ///
  /// - Throws: what preparing the input threw.
  static func open(access: any MicrophoneAccess, input: () -> any VoiceAudioInput) throws
    -> AudioEngineVoiceSource?
  {
    guard access.isGranted else { return nil }
    let input = input()
    var opened = false
    defer { if !opened { input.stop() } }
    try input.prepare()
    let format = input.format
    guard format.sampleRate > 0, format.channelCount > 0,
      let output = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: format, to: output)
    else { return nil }
    opened = true
    return AudioEngineVoiceSource(input: input, converter: converter, outputFormat: output)
  }

  /// The microphone through the app's `AVAudioEngine`, or nil without the grant.
  ///
  /// - Throws: when the audio session does not take the record category or go active.
  static func open(access: any MicrophoneAccess) throws -> AudioEngineVoiceSource? {
    try open(access: access) { EngineVoiceInput() }
  }

  func start() throws {
    // A source stopped for a pause records again from nothing
    condition.withLock {
      stopped = false
      failed = false
      held = []
    }
    try input.start(
      deliver: { [weak self] buffer in self?.take(buffer) },
      failed: { [weak self] in self?.fail() })
  }

  func read(into buffer: inout [Int16], count: Int) -> Int {
    condition.lock()
    defer { condition.unlock() }
    while held.isEmpty && !stopped && !failed && !released { condition.wait() }
    if held.isEmpty { return failed && !stopped ? -1 : 0 }
    let taken = min(count, held.count)
    for index in 0..<taken { buffer[index] = held[index] }
    held.removeFirst(taken)
    return taken
  }

  func stop() {
    condition.withLock {
      stopped = true
      condition.broadcast()
    }
    input.stop()
  }

  func release() {
    let first = condition.withLock {
      defer {
        released = true
        held = []
        condition.broadcast()
      }
      return !released
    }
    if first { input.stop() }
  }

  /// Converts `buffer` and holds what fits.
  private func take(_ buffer: AVAudioPCMBuffer) {
    if converter.inputFormat != buffer.format {
      guard let other = AVAudioConverter(from: buffer.format, to: outputFormat) else {
        fail()
        return
      }
      converter = other
    }
    let frames =
      AVAudioFrameCount(
        (Double(buffer.frameLength) * Double(sampleRate) / buffer.format.sampleRate).rounded(.up))
      + 16
    guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: frames) else {
      return
    }
    let feed = ConverterFeed(buffer, endOfStream: false)
    var error: NSError?
    let status = converter.convert(to: converted, error: &error) { _, inputStatus in
      feed.next(inputStatus)
    }
    guard status != .error, let samples = converted.int16ChannelData else {
      fail()
      return
    }
    let count = Int(converted.frameLength)
    condition.withLock {
      if stopped || released { return }
      let room = max(0, capacity - held.count)
      held.append(contentsOf: UnsafeBufferPointer(start: samples[0], count: min(count, room)))
      condition.broadcast()
    }
  }

  private func fail() {
    condition.withLock {
      failed = true
      condition.broadcast()
    }
  }
}

/// What `EngineVoiceInput` does with the audio session: `AVAudioSession` outside tests.
protocol VoiceAudioSession: AnyObject {
  var category: AVAudioSession.Category { get }
  var mode: AVAudioSession.Mode { get }
  var categoryOptions: AVAudioSession.CategoryOptions { get }

  func setCategory(
    _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
    options: AVAudioSession.CategoryOptions
  ) throws

  func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
}

extension AVAudioSession: VoiceAudioSession {}

/// The microphone's input node of an `AVAudioEngine`, under an `AVAudioSession` in the record
/// category from `prepare()` until `stop()`: `VoiceAudioInput` outside tests. The input node has a
/// format to record from only while the session takes input, so `format` is read once it is
/// active. An interruption (a call) or a change of the engine's configuration (a route change)
/// stops it and reports `failed`.
///
/// The session's category, mode and options are saved before it is taken and put back once it is
/// let go of, on every path (`stop()`, a failed `start`, a session that does not go active), so a
/// recording leaves the session as playback found it: in `.record` nothing plays.
///
/// `@unchecked Sendable`: the engine, the session's state and the observers are touched under
/// `lock` only.
final class EngineVoiceInput: VoiceAudioInput, @unchecked Sendable {
  /// A session's category, mode and options, as they were before it was taken.
  private struct SessionSetting {
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode
    let options: AVAudioSession.CategoryOptions
  }

  private let engine = AVAudioEngine()
  private let session: any VoiceAudioSession
  private let lock = NSLock()
  private var observers: [any NSObjectProtocol] = []
  /// What the session was set to before `activate()` took it; nil while it is not taken.
  private var saved: SessionSetting?
  private var running = false
  private let log = NyxLog(.attachments)

  init(session: any VoiceAudioSession = AVAudioSession.sharedInstance()) {
    self.session = session
  }

  func prepare() throws {
    try lock.withLock { try activate() }
  }

  var format: AVAudioFormat {
    lock.withLock { engine.inputNode.outputFormat(forBus: 0) }
  }

  func start(
    deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
    failed: @escaping @Sendable () -> Void
  ) throws {
    try lock.withLock {
      try activate()
      let node = engine.inputNode
      let format = node.outputFormat(forBus: 0)
      node.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in deliver(buffer) }
      let center = NotificationCenter.default
      let stopped: @Sendable (Notification) -> Void = { [weak self] _ in
        self?.stop()
        failed()
      }
      observers = [
        center.addObserver(
          forName: AVAudioSession.interruptionNotification, object: session, queue: nil,
          using: stopped),
        center.addObserver(
          forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil, using: stopped),
      ]
      engine.prepare()
      do {
        try engine.start()
      } catch {
        node.removeTap(onBus: 0)
        for observer in observers { center.removeObserver(observer) }
        observers = []
        deactivate()
        throw error
      }
      running = true
    }
  }

  func stop() {
    lock.withLock {
      if running {
        running = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
      }
      deactivate()
    }
  }

  struct CallHoldsAudioSessionError: Error {}

  /// Saves the session's setting, puts it in the record category and makes it active, unless it
  /// already is; a session that does not go active gets its setting back. Under `lock`.
  private func activate() throws {
    guard saved == nil else { return }
    guard !CallAudioOwnership.isHeld else { throw CallHoldsAudioSessionError() }
    let previous = SessionSetting(
      category: session.category, mode: session.mode, options: session.categoryOptions)
    try session.setCategory(.record, mode: .default, options: [])
    do {
      try session.setActive(true, options: [])
    } catch {
      restore(previous)
      throw error
    }
    saved = previous
  }

  /// Lets go of the session `activate()` took, if it did, and puts its setting back. Under `lock`.
  private func deactivate() {
    guard let previous = saved else { return }
    saved = nil
    do {
      try session.setActive(false, options: .notifyOthersOnDeactivation)
    } catch {
      // The type only
      log.warning("Audio session not deactivated: \(String(describing: type(of: error)))")
    }
    restore(previous)
  }

  /// Sets the session back to `setting`. Under `lock`.
  private func restore(_ setting: SessionSetting) {
    do {
      try session.setCategory(setting.category, mode: setting.mode, options: setting.options)
    } catch {
      // The type only
      log.warning("Audio session category not restored: \(String(describing: type(of: error)))")
    }
  }
}
