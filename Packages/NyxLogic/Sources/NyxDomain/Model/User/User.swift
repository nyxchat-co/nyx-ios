import NyxFoundation

/// The person using this device, as far as the app keeps it: a display name, an avatar and whether
/// biometric unlock is on. Identity on the wire is the DID each conversation was set up with, not
/// a field of this struct.
public struct User: Sendable, Hashable {
  /// The user's chosen display name.
  public var displayName: String
  /// URL or path of the user's avatar image.
  public var avatar: String?
  /// Whether biometric authentication is enabled.
  public var biometricsEnabled: Bool
  /// Whether the user has set a profile picture, and the revision it holds.
  public var hasPicture: Bool
  public var pictureRev: Int64

  public init(
    displayName: String, avatar: String?, biometricsEnabled: Bool, hasPicture: Bool = false,
    pictureRev: Int64 = 0
  ) {
    self.displayName = displayName
    self.avatar = avatar
    self.biometricsEnabled = biometricsEnabled
    self.hasPicture = hasPicture
    self.pictureRev = pictureRev
  }

  /// The reference of the user's own picture, nil when there is none.
  public var pictureRef: AttachmentImageRef? {
    hasPicture ? .avatar(of: nil, rev: pictureRev) : nil
  }

  /// The initials of the display name for an avatar placeholder: the first character of each of
  /// the first two non-empty words between single spaces, uppercased. "John Doe" gives "JD",
  /// "Alice" gives "A".
  ///
  /// A character is uppercased scalar by scalar by the single-character mapping Kotlin's
  /// `uppercaseChar` applies (`simpleUppercase(_:)`), so `ß` stays as it is. The first character is
  /// a whole grapheme: an emoji, or a letter with a combining mark, stays whole where Kotlin takes
  /// its first UTF-16 unit.
  public var initials: String {
    displayName.split(separator: " ", omittingEmptySubsequences: true)
      .compactMap(\.first)
      .prefix(2)
      .map(Self.uppercased)
      .joined()
  }

  /// `character` with each scalar replaced by `simpleUppercase(_:)`.
  private static func uppercased(_ character: Character) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: character.unicodeScalars.map(simpleUppercase))
    return String(scalars)
  }

  /// The uppercase of `scalar` as one scalar, as Java's `Character.toUpperCase(char)` gives it
  /// (`KotlinText.uppercaseChar(_:)`): `ß`, whose uppercase and titlecase are two, stays itself.
  static func simpleUppercase(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
    KotlinText.uppercaseChar(scalar)
  }
}

/// A language the app supports.
public struct Language: Sendable, Hashable {
  /// The language code, such as `en`, `es` or `fr`.
  public var code: String
  /// The language's own name for itself, such as `English`, `Español` or `Français`.
  public var displayName: String
  public var isSelected: Bool

  public init(code: String, displayName: String, isSelected: Bool = false) {
    self.code = code
    self.displayName = displayName
    self.isSelected = isSelected
  }
}

/// Where the app opens. The domain decides; the UI maps each value to a navigation route. The raw
/// value is the Kotlin name.
public enum StartDestination: String, Sendable, Hashable, CaseIterable {
  /// Onboarding has not finished on this device: start it.
  case welcome = "WELCOME"

  /// Onboarding finished earlier on this device: unlock with the PIN or biometrics.
  case login = "LOGIN"

  /// The check failed and a key vault is on the device, so an account may be too: open nothing
  /// and check again.
  case undecided = "UNDECIDED"
}

/// The state of the camera permission. The raw value is the Kotlin name.
public enum CameraPermissionState: String, Sendable, Hashable, CaseIterable {
  case granted = "GRANTED"
  case denied = "DENIED"
  case notRequested = "NOT_REQUESTED"
  case permanentlyDenied = "PERMANENTLY_DENIED"
}

/// The network connectivity state. The raw value is the Kotlin name.
public enum NetworkStatus: String, Sendable, Hashable, CaseIterable {
  /// A network interface is up and the internet is reachable.
  case connected = "CONNECTED"

  /// A network interface (cellular or Wi-Fi) is up, but the internet is poorly or not reachable.
  case poorConnection = "POOR_CONNECTION"

  /// No network interface is up.
  case noConnection = "NO_CONNECTION"
}

/// The result of one QR code scan.
public struct QrScanResult: Sendable, Hashable {
  public var code: String
  /// When the code was scanned, in milliseconds since 1970.
  public var timestamp: Int64

  public init(code: String, timestamp: Int64 = SystemClock().currentTimeMillis) {
    self.code = code
    self.timestamp = timestamp
  }
}
