import Observation

/// The in-app camera's microphone (`docs/protocols/attachments.md`, "On the device"): whether the
/// microphone is granted, whether the user refused it, and whether the recording under way has
/// sound, so that what the screen says about sound is what is recorded.
///
/// The grant is read again whenever the screen becomes active (`onPermissionChecked(_:)`), since
/// one given in Settings is not seen otherwise, and once more when a recording starts
/// (`onRecordingStart(grantedNow:)`): that one reading decides both the recording's sound and the
/// line. While a recording is under way the line follows that recording, so a grant given
/// meanwhile does not hide it for a recording that stays silent.
///
/// The chat's `MicrophoneGate` decides when its mic asks; this one says what a recording has, a
/// different question, so the two share only the `MicrophonePermission` port they read the grant
/// through. Internal: the attachment layer's public `MicrophoneAccess` port has the same name.
@MainActor
@Observable
final class MicrophoneAccess {
  /// The microphone is granted, as last read.
  private(set) var granted: Bool

  /// The user refused the microphone when asked; cleared once it is granted.
  private(set) var refused: Bool

  /// Whether the recording under way has sound; nil while nothing records.
  private var recordingWithSound: Bool?

  init(granted: Bool, refused: Bool = false) {
    self.granted = granted
    self.refused = refused
  }

  /// Whether the screen says the video records without sound.
  var recordsWithoutSound: Bool {
    recordingWithSound.map { !$0 } ?? (!granted && refused)
  }

  /// The answer to the in-app request.
  func onPermissionResult(_ granted: Bool) {
    self.granted = granted
    refused = !granted
  }

  /// The grant as read now, outside the in-app request: when the screen becomes active, or as a
  /// recording starts.
  func onPermissionChecked(_ granted: Bool) {
    self.granted = granted
    if granted { refused = false }
  }

  /// A recording starts with the grant as read now (`grantedNow`); returns whether it records
  /// sound.
  func onRecordingStart(grantedNow: Bool) -> Bool {
    onPermissionChecked(grantedNow)
    recordingWithSound = grantedNow
    return grantedNow
  }

  /// The recording ended, kept or not: the line follows the grant again.
  func onRecordingEnd() {
    recordingWithSound = nil
  }
}
