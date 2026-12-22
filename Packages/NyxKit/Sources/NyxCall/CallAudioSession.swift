import AVFoundation
import LiveKitWebRTC
import NyxDomain
import NyxFoundation
import os

/// The audio session of every call, one-to-one and group, and its only owner. Two-way voice with
/// Bluetooth headsets; the loudspeaker is the video chat mode and the earpiece the voice chat mode,
/// with no `.defaultToSpeaker` and no output override.
///
/// libwebrtc sets the session to its own configuration when its audio unit starts, and a category
/// or mode change under the voice processing unit restarts it without echo cancellation. So its
/// configuration is set to the session's own values first, and its start finds nothing to change.
/// The session is set only when a value differs: CallKit's start and answer, its activation, and
/// the person's own pick of the loudspeaker or the earpiece.
public enum CallAudioSession {
  static let category = AVAudioSession.Category.playAndRecord
  static let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .allowBluetoothA2DP]

  private static let log = NyxLog(.app)
  /// The route the call is on now: the person's own pick, or the one the call started with. A
  /// re-activation by CallKit puts the session back on it.
  private static let pick = OSAllocatedUnfairLock(initialState: false)

  /// Whether the call is on the loudspeaker now.
  static var isLoudspeaker: Bool { pick.withLock { $0 } }

  static func mode(loudspeaker: Bool) -> AVAudioSession.Mode {
    loudspeaker ? .videoChat : .voiceChat
  }

  static func webRTCConfiguration(loudspeaker: Bool) -> LKRTCAudioSessionConfiguration {
    let configuration = LKRTCAudioSessionConfiguration.webRTC()
    configuration.category = category.rawValue
    configuration.mode = mode(loudspeaker: loudspeaker).rawValue
    configuration.categoryOptions = options
    return configuration
  }

  /// Notes the route a call starts on, before the session is set for it.
  static func choose(loudspeaker: Bool) {
    pick.withLock { $0 = loudspeaker }
  }

  /// Puts the call on the loudspeaker or the earpiece, libwebrtc's configuration first. Both writes
  /// and the pick happen under one lock, so two callers cannot interleave.
  public static func apply(loudspeaker: Bool, to session: AVAudioSession = .sharedInstance()) {
    pick.withLock { current in
      current = loudspeaker
      LKRTCAudioSessionConfiguration.setWebRTC(webRTCConfiguration(loudspeaker: loudspeaker))
      let mode = mode(loudspeaker: loudspeaker)
      // iOS may add .defaultToSpeaker by itself in the video chat mode; that is not a change
      guard
        session.category != category || session.mode != mode
          || session.categoryOptions.subtracting(.defaultToSpeaker) != options
      else { return }
      do {
        try session.setCategory(category, mode: mode, options: options)
      } catch {
        log.warning("The call audio session could not be configured: \(errorTypeName(error))")
      }
    }
  }

  /// The session's category, mode, options and output, for the device log: a warning, so that it
  /// is kept. It names no one.
  static func logState(_ moment: String, _ session: AVAudioSession = .sharedInstance()) {
    let output = session.currentRoute.outputs.first?.portType.rawValue ?? "none"
    log.warning(
      "Call audio session \(moment): \(session.category.rawValue) \(session.mode.rawValue) "
        + "options \(session.categoryOptions.rawValue), output \(output)")
  }
}
