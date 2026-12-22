/// The microphone grant as the chat's mic and the in-app camera's video mode ask for it: Android's
/// `RECORD_AUDIO` checks and request, and its `openAppDetailsSettings`. The composition root wires
/// it to the attachment layer's `MicrophoneAccess` and the app's Settings page.
///
/// It lives in the design system because the chat and the camera ask for the same grant, and a
/// feature module sees no other feature module.
@MainActor
public protocol MicrophonePermission: AnyObject {
  /// Whether the user granted the microphone.
  var isGranted: Bool { get }

  /// Asks the user when they have not answered yet, and returns whether it is granted. iOS asks
  /// once: after a refusal it answers false at once, with no dialog.
  func request() async -> Bool

  /// Opens Nyx's page in Settings, where its permissions are.
  ///
  /// - Returns: false when it did not open.
  func openSettings() -> Bool
}
