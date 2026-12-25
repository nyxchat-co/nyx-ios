import NyxDesignSystem

/// The microphone of a call, asked for where a call starts, as Android does: the system's question
/// the first time, and after a refusal a notice that leads to the app's page in Settings.
@MainActor
final class CallMicrophone {
  private let permission: any MicrophonePermission
  private let isAppActive: @MainActor () -> Bool
  /// Starts the capture of the call in progress anew, which began while the microphone was not
  /// granted.
  private let restartCapture: @Sendable () async -> Void
  private var showRefused: @MainActor () -> Void = {}
  private var checkedCall: String?

  init(
    permission: any MicrophonePermission, isAppActive: @escaping @MainActor () -> Bool,
    restartCapture: @escaping @Sendable () async -> Void
  ) {
    self.permission = permission
    self.isAppActive = isAppActive
    self.restartCapture = restartCapture
  }

  func connect(showRefused: @escaping @MainActor () -> Void) { self.showRefused = showRefused }

  func openSettings() { _ = permission.openSettings() }

  /// Whether a call may start, join or be answered. False when the microphone is refused, which it
  /// says. Outside the active app iOS shows no question, so a call the system took goes on and is
  /// asked about in `check(callID:)`.
  func allows() async -> Bool {
    guard !permission.isGranted, isAppActive() else { return true }
    if await permission.request() { return true }
    showRefused()
    return false
  }

  /// The call `callID` is up and the app is on screen: one answered from the lock screen is asked
  /// about here, once.
  func check(callID: String) async {
    guard checkedCall != callID, isAppActive() else { return }
    checkedCall = callID
    guard !permission.isGranted, await allows() else { return }
    await restartCapture()
  }
}
