import Foundation
import NyxDomain

/// The pins of one host, with support for pin rotation.
public struct CertificatePinningConfig: Sendable, Hashable {
  /// The host pattern the pins apply to, as OkHttp's `CertificatePinner` reads it
  /// (`CertificatePinner.matches(_:pattern:)`): `mediator.nyxchat.co` names that host only, and
  /// `*.example.com` would name exactly one label in front of the domain.
  public let domain: String

  /// Every pin of the host, current or not.
  public let pins: [CertificatePin]

  /// Whether ATS pins the subdomains too (`NSIncludesSubdomains` in `App/Info.plist`). The
  /// in-app pinner reads `domain` alone, as Android's does.
  public let includeSubdomains: Bool

  /// Whether Android enforces the pins in a debug build. The iOS pinner enforces them in every
  /// build, as ATS does, so iOS reads it nowhere.
  public let enforceInDebug: Bool

  public init(
    domain: String,
    pins: [CertificatePin],
    includeSubdomains: Bool = true,
    enforceInDebug: Bool = false
  ) {
    self.domain = domain
    self.pins = pins
    self.includeSubdomains = includeSubdomains
    self.enforceInDebug = enforceInDebug
  }

  /// The pins valid at `date`, in their order.
  public func validPins(at date: Date = Date()) -> [String] {
    pins.filter { $0.isValid(at: date) }.map(\.pin)
  }

  /// True when a pin expires before `daysThreshold` days from `now`: Android's
  /// `hasExpiringSoonPins`.
  ///
  /// Android counts the threshold as `daysThreshold * 24 * 60 * 60 * 1000L`, whose first three
  /// products are 32-bit `Int`s, so a threshold past 24,855 days wraps there; the port wraps the
  /// same way.
  public func hasExpiringSoonPins(daysThreshold: Int = 30, now: Date = Date()) -> Bool {
    let days = Int32(truncatingIfNeeded: daysThreshold)
    let thresholdMillis = Int64(days &* 24 &* 60 &* 60) &* 1_000
    let threshold = javaDate(millis: javaMillis(now) &+ thresholdMillis)
    return pins.contains { pin in
      pin.expirationDate.map { javaMillis($0) < javaMillis(threshold) } ?? false
    }
  }
}

/// One certificate pin, with an optional activation and expiration: the port of nyx-android's
/// `CertificatePin`.
public struct CertificatePin: Sendable, Hashable {
  /// `sha256/` and the base64 SHA-256 of a certificate's SubjectPublicKeyInfo.
  public let pin: String

  /// What the pinned key is, for people reading the configuration.
  public let description: String?

  /// The pin is valid only after this instant, when there is one.
  public let activationDate: Date?

  /// The pin is valid only before this instant, when there is one.
  public let expirationDate: Date?

  public init(
    pin: String,
    description: String? = nil,
    activationDate: Date? = nil,
    expirationDate: Date? = nil
  ) {
    self.pin = pin
    self.description = description
    self.activationDate = activationDate
    self.expirationDate = expirationDate
  }

  /// True when `date` is strictly after the activation and strictly before the expiration, each
  /// compared in whole milliseconds as `java.util.Date` compares them.
  public func isValid(at date: Date = Date()) -> Bool {
    let now = javaMillis(date)
    let isAfterActivation = activationDate.map { javaMillis($0) < now } ?? true
    let isBeforeExpiration = expirationDate.map { javaMillis($0) > now } ?? true
    return isAfterActivation && isBeforeExpiration
  }
}

/// The certificate pins of every host the app pins: the port of nyx-android's `CertificatePins`,
/// pin for pin. `App/Info.plist` pins the same set through ATS (`NSPinnedDomains`), and
/// `ATSPinParityTests` holds the two together.
///
/// Threat model, as Android states it: a network-position attacker with a CA the device trusts (a
/// hostile ISP, a captive portal, an MDM profile, a state actor able to coerce a CA) intercepting
/// the DIDComm transport to the Navia mediator and the attachment blobs with a validly chaining
/// certificate (OWASP MASVS-NETWORK-1, CWE-295).
///
/// Mediator pin set (`mediator.nyxchat.co`)
///
/// The mediator runs on Nyx's own VPS behind Caddy, which gets its certificate from Let's Encrypt.
/// Live chain observed 2026-11-21:
///
///     mediator.nyxchat.co -> YE2 (until 2028-09-02) -> Root YE (cross-signed by ISRG Root X2)
///       -> ISRG Root X2 (cross-signed by ISRG Root X1) -> ISRG Root X1
///
/// Every pin is the base64 SHA-256 of a certificate's SubjectPublicKeyInfo, from Let's Encrypt's
/// own list (https://letsencrypt.org/certificates/). Roots only: a root's key is the same in its
/// self-signed and cross-signed forms, so one pin covers every path that ends at it.
///
/// Why roots and not the leaf or an intermediate: the leaf renews about every 60 days, and Let's
/// Encrypt rotates its intermediates (the Gen-Y `YE1` to `YE3` and `YR1` to `YR3` sets) without
/// notice and picks one per issuance. Pinning either bricks the app at a renewal. The pins are the
/// four roots a Gen-Y issuance can end at: Root YE and Root YR (the EC and RSA Gen-Y roots) and
/// ISRG Root X2 and X1, which cross-sign them: a device whose trust store lacks the Gen-Y roots
/// builds the chain up to X2 or X1 and ends there. The residual risk is that any certificate Let's
/// Encrypt issues for this name satisfies the pin; Let's Encrypt only issues to whoever proves
/// control of the name, the accepted trade-off for a host whose certificate lifecycle Nyx does not
/// choose.
///
/// Rotation: re-verify this set when Let's Encrypt announces a new root, and before any release
/// after 2035-06-04 (ISRG Root X1 expires; Root X2 runs to 2040-09-17, YE and YR to 2045-09-02).
public enum CertificatePins {
  /// ISRG Root X1: notBefore 2015-06-04T11:04:38Z.
  static let isrgRootX1ActivationMillis: Int64 = 1_433_415_878_000
  /// ISRG Root X1: notAfter 2035-06-04T11:04:38Z.
  static let isrgRootX1ExpirationMillis: Int64 = 2_064_567_878_000
  /// ISRG Root X2: notBefore 2020-09-04T00:00:00Z.
  static let isrgRootX2ActivationMillis: Int64 = 1_599_177_600_000
  /// ISRG Root X2: notAfter 2040-09-17T16:00:00Z.
  static let isrgRootX2ExpirationMillis: Int64 = 2_231_510_400_000
  /// Root YE and Root YR, self-signed: notBefore 2025-09-03T00:00:00Z.
  static let isrgGenYActivationMillis: Int64 = 1_756_857_600_000
  /// Root YE and Root YR, self-signed: notAfter 2045-09-02T23:59:59Z.
  static let isrgGenYExpirationMillis: Int64 = 2_388_009_599_000

  /// The Navia mediator, on Nyx's own VPS behind Caddy with Let's Encrypt: the exact host
  /// `mediator.nyxchat.co`, no subdomain. The WebSocket (`wss://mediator.nyxchat.co/ws`) and the
  /// blob relay (`/blob/v1/<handle>`) are the same origin, so one configuration covers both.
  ///
  /// Live chain observed 2026-11-21: `mediator.nyxchat.co`, YE2, Root YE (by X2), ISRG Root X2 (by
  /// X1), ISRG Root X1.
  public static let mediatorConfig = CertificatePinningConfig(
    domain: "mediator.nyxchat.co", pins: letsEncryptRoots, includeSubdomains: false,
    enforceInDebug: false)

  /// The payment issuer, `pay.nyxchat.co`, on the same VPS behind the same Caddy, so it gets
  /// the same four roots and no subdomain.
  public static let payConfig = CertificatePinningConfig(
    domain: "pay.nyxchat.co", pins: letsEncryptRoots, includeSubdomains: false,
    enforceInDebug: false)

  /// The four ISRG roots a Gen-Y issuance can end at, for every Nyx host behind Caddy.
  static let letsEncryptRoots: [CertificatePin] = [
    CertificatePin(
      pin: "sha256/C5+lpZ7tcVwmwQIMcRtPbsQtWLABXhQzejna0wHFr8M=",
      description:
        "ISRG Root X1 (RSA-4096) - self-signed; where the chain ends on a device that trusts X1",
      activationDate: javaDate(millis: isrgRootX1ActivationMillis),
      expirationDate: javaDate(millis: isrgRootX1ExpirationMillis)),
    CertificatePin(
      pin: "sha256/diGVwiVYbubAI3RW4hB9xU8e/CH2GnkuvVFZE8zmgzI=",
      description:
        "ISRG Root X2 (EC P-384) - cross-signed by X1; signs Root YE in the live chain",
      activationDate: javaDate(millis: isrgRootX2ActivationMillis),
      expirationDate: javaDate(millis: isrgRootX2ExpirationMillis)),
    CertificatePin(
      pin: "sha256/sCkq5UWXjg+7mKu9lMhhYF5bGLsy7VI/UNW3tccdR7w=",
      description:
        "Root YE (EC Gen-Y root) - cross-signed by X2; root of the YE2 intermediate served today",
      activationDate: javaDate(millis: isrgGenYActivationMillis),
      expirationDate: javaDate(millis: isrgGenYExpirationMillis)),
    CertificatePin(
      pin: "sha256/fk6IOKit1ild5647BH06ujSIq5XbCgqlbYl6ANhhi88=",
      description:
        "Root YR (RSA Gen-Y root) - cross-signed by X1; root of the YR1 to YR3 intermediates, not served today",
      activationDate: javaDate(millis: isrgGenYActivationMillis),
      expirationDate: javaDate(millis: isrgGenYExpirationMillis)),
  ]

  /// The hosts the blob HTTP client talks to: the mediator, for the relay.
  public static let blobHostConfigs: [CertificatePinningConfig] = [mediatorConfig]

  /// The configuration for `domain`: an exact host match, in any letter case, so a subdomain, a
  /// parent domain or a lookalike gets none.
  ///
  /// Fail-closed by omission, as on Android: a host with no entry gets no pin. Add a configuration
  /// before shipping any new host, rather than relying on the system trust store alone.
  public static func configForDomain(_ domain: String) -> CertificatePinningConfig? {
    allConfigs().first { KotlinText.equalsIgnoringCase(domain, $0.domain) }
  }

  /// Every configuration: the mediator's and the issuer's.
  public static func allConfigs() -> [CertificatePinningConfig] { [mediatorConfig, payConfig] }
}

/// `date` in whole milliseconds since 1970, rounded down, as `java.util.Date.getTime()` holds it.
func javaMillis(_ date: Date) -> Int64 {
  Int64((date.timeIntervalSince1970 * 1_000).rounded(.down))
}

/// The instant `millis` milliseconds after 1970.
func javaDate(millis: Int64) -> Date {
  Date(timeIntervalSince1970: TimeInterval(millis) / 1_000)
}
