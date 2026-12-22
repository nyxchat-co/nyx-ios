import NyxDesignSystem
import Observation

/// Why the composer shows the microphone's reason (`docs/protocols/attachments.md`, "On the
/// device"), and so what its action does: nyx-android's `MicrophoneRefusal`. The raw value is the
/// Kotlin name.
enum MicrophoneRefusal: String, Sendable, Hashable, CaseIterable {
  /// Refused, and the system will ask again: the action asks.
  case askAgain = "ASK_AGAIN"
  /// Refused for good: a request comes back refused without a dialog, so the action opens Nyx's
  /// page in Settings instead. iOS asks once, so every refusal it reports is this one.
  case openSettings = "OPEN_SETTINGS"
}

/// What a request for the microphone came to: nothing to show once `granted`; otherwise, by
/// `canAskAgain`, whether the action asks again or opens Settings. nyx-android's
/// `microphoneRefusalOf`.
func microphoneRefusalOf(granted: Bool, canAskAgain: Bool) -> MicrophoneRefusal? {
  if granted { return nil }
  return canAskAgain ? .askAgain : .openSettings
}

/// The chat's microphone grant, asked the way the in-app camera asks for its own
/// (`docs/protocols/attachments.md`, "On the device"): checked when the mic is pressed, requested
/// at once when missing, and a refusal shows why it is needed under the composer, with a way to ask
/// again (`refusal`). A refusal the system will not ask about again points at Nyx's page in
/// Settings instead, and a grant made there clears the reason when the chat comes back
/// (`onScreenStarted()`). A grant starts nothing, since the press the dialog interrupted is over:
/// the next hold records. nyx-android keeps the same in `ChatScreen`.
///
/// A press or a tap on the action while the system's dialog is up asks nothing more, so one dialog
/// is up at a time.
@MainActor
@Observable
final class MicrophoneGate {
  /// Why the composer shows the microphone's reason; nil while it shows none.
  private(set) var refusal: MicrophoneRefusal?

  /// The request on screen, until the user answers it.
  @ObservationIgnored private(set) var request: Task<Void, Never>?

  @ObservationIgnored private let permission: (any MicrophonePermission)?

  /// Without `permission` the mic goes straight to the recorder, which checks the grant itself and
  /// records nothing without it.
  init(permission: (any MicrophonePermission)?) {
    self.permission = permission
  }

  /// The mic was pressed: `startRecording` at once when the microphone is granted, the request
  /// otherwise.
  func onVoicePress(startRecording: () -> Void) {
    guard let permission else {
      startRecording()
      return
    }
    if permission.isGranted {
      refusal = nil
      startRecording()
    } else {
      requestPermission(permission)
    }
  }

  /// The reason's action: Settings once the system no longer asks, the request otherwise.
  ///
  /// - Returns: false when Settings did not open, which the screen says in a toast.
  func onAllowMicrophone() -> Bool {
    guard let permission else { return true }
    if refusal == .openSettings {
      return permission.openSettings()
    }
    requestPermission(permission)
    return true
  }

  /// The chat came back to the foreground: a grant made in Settings meanwhile clears the reason.
  func onScreenStarted() {
    if permission?.isGranted == true { refusal = nil }
  }

  private func requestPermission(_ permission: any MicrophonePermission) {
    guard request == nil else { return }
    request = Task { [weak self] in
      let granted = await permission.request()
      guard let self else { return }
      // iOS asks once: a refusal stands until the user changes it in Settings
      refusal = microphoneRefusalOf(granted: granted, canAskAgain: false)
      request = nil
    }
  }
}
