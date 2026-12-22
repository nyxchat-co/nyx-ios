/// How the scanner got the invite code it answered, as stored in `conversations.scan_intake` of its
/// PENDING row: nyx-android's `ScanIntake`. Only `camera` can verify a contact: a code that arrived
/// as a link has been through some channel, and nothing says who else saw it. A link is
/// `link` however it was opened, so a tap inside a Nyx chat counts the same as one from outside.
public enum ScanIntake: String, Sendable, Hashable {
  /// The code was read off the other phone's screen with this device's camera.
  case camera = "CAMERA"

  /// An invite link, opened from outside Nyx or inside it.
  case link = "LINK"
}

/// How a contact was verified, as stored in `conversations.verified_via`: nyx-android's
/// `VerifiedVia`. Every route gives the same mark; the method is kept for the day it matters and is
/// not shown.
public enum VerifiedVia: String, Sendable, Hashable {
  /// First contact in person: the code was shown on a screen and read with the camera.
  case invite = "INVITE"

  /// A later in-person scan of the profile code, answered with a `contact-confirm`.
  case scan = "SCAN"

  /// A verification link opened from outside Nyx.
  case link = "LINK"

  /// The user compared the 60 digits.
  case digits = "DIGITS"
}
