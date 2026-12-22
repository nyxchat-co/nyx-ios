import UIKit

/// The haptics of the voice-note controls. UIKit's generators already stay quiet where the system
/// has touch feedback off.
@MainActor
enum VoiceHaptics {
  static func recordingStarted() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }

  static func recordingLocked() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }

  static func recordingCancelled() {
    UINotificationFeedbackGenerator().notificationOccurred(.warning)
  }

  static func sent() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}
