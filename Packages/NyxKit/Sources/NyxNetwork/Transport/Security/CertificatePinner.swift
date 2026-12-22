import CryptoKit
import Foundation
import NyxFoundation

/// The pins a TLS session is checked against, by host: the port of OkHttp's `CertificatePinner`
/// as nyx-android's `NetworkModule` builds it from `CertificatePins`.
///
/// A host matches a pin's pattern as OkHttp matches it:
/// - `example.com` matches that host only;
/// - `*.example.com` matches exactly one label in front of the domain: `www.example.com`, not
///   `example.com` nor `a.b.example.com`;
/// - `**.example.com` matches any number of labels in front of it, none included.
///
/// A host that matches no pin is not pinned and is left to the system trust store (and ATS). A
/// pinned host's chain passes when any certificate in the chain the system built and trusted has a
/// SubjectPublicKeyInfo whose SHA-256 is one of the host's pins.
public struct CertificatePinner: Sendable, Equatable {
  /// One pattern and one pin.
  public struct Pin: Sendable, Hashable, CustomStringConvertible {
    /// The host pattern, in lower case.
    public let pattern: String

    /// The SHA-256 of the pinned SubjectPublicKeyInfo.
    public let hash: Data

    /// `sha256/` and the base64 of `hash`, as OkHttp writes a pin.
    public var description: String { "sha256/" + hash.base64EncodedString() }

    /// True when `host` matches `pattern` by the rules of `CertificatePinner`.
    public func matches(_ host: String) -> Bool {
      CertificatePinner.matches(host, pattern: pattern)
    }
  }

  /// Why a pin could not be added, as OkHttp's `Pin` refuses one with an `IllegalArgumentException`.
  public enum PinError: Error, Equatable {
    /// The pattern has a `*` other than a leading `*.` or `**.`, or is empty.
    case unexpectedPattern
    /// The pin does not start with `sha256/`. OkHttp also takes `sha1/`, which nyx-android never
    /// uses, so the port takes SHA-256 pins only.
    case unsupportedHashAlgorithm
    /// The pin's hash is not 32 bytes of standard base64.
    case invalidHash
  }

  /// Every pin, in the order added.
  public let pins: [Pin]

  /// A pinner with no pin, which pins no host.
  public init() {
    pins = []
  }

  private init(pins: [Pin]) {
    self.pins = pins
  }

  /// This pinner with `pins` added for `pattern`: OkHttp's `CertificatePinner.Builder.add`.
  public func adding(_ pattern: String, pins newPins: [String]) throws(PinError)
    -> CertificatePinner
  {
    let canonical = pattern.lowercased()
    let starIndex = canonical.firstIndex(of: "*")
    let validPattern: Bool
    if canonical.hasPrefix("**.") {
      validPattern = canonical.dropFirst(2).firstIndex(of: "*") == nil
    } else if canonical.hasPrefix("*.") {
      validPattern = canonical.dropFirst(1).firstIndex(of: "*") == nil
    } else {
      validPattern = starIndex == nil
    }
    guard validPattern, !canonical.isEmpty else { throw .unexpectedPattern }
    var added = pins
    for pin in newPins {
      guard pin.hasPrefix(Self.sha256Prefix) else { throw .unsupportedHashAlgorithm }
      guard let hash = Data(base64Encoded: String(pin.dropFirst(Self.sha256Prefix.count))),
        hash.count == SHA256.byteCount
      else { throw .invalidHash }
      added.append(Pin(pattern: canonical, hash: hash))
    }
    return CertificatePinner(pins: added)
  }

  /// The pins whose pattern `host` matches, in the order added: OkHttp's `findMatchingPins`.
  public func findMatchingPins(_ host: String) -> [Pin] {
    let canonical = host.lowercased()
    return pins.filter { $0.matches(canonical) }
  }

  /// Whether `host` may go on with a chain whose SubjectPublicKeyInfo hashes are
  /// `chainSPKIHashes`: true when no pin names the host, or when one of its pins is among the
  /// hashes. OkHttp's `check`, which throws `SSLPeerUnverifiedException` where this is false.
  public func accepts(_ host: String, chainSPKIHashes: [Data]) -> Bool {
    let matching = findMatchingPins(host)
    if matching.isEmpty { return true }
    return chainSPKIHashes.contains { hash in matching.contains { $0.hash == hash } }
  }

  /// `host` matches `pattern`, both in lower case, by OkHttp's rules (see the type).
  static func matches(_ host: String, pattern: String) -> Bool {
    let hostUnits = Array(host.utf16)
    let patternUnits = Array(pattern.utf16)
    if pattern.hasPrefix("**.") {
      // With ** an empty prefix matches, so the dot is left out of the suffix
      let suffix = patternUnits.dropFirst(3)
      let prefixLength = hostUnits.count - suffix.count
      guard prefixLength >= 0, hostUnits.suffix(suffix.count).elementsEqual(suffix) else {
        return false
      }
      return prefixLength == 0 || hostUnits[prefixLength - 1] == dot
    }
    if pattern.hasPrefix("*.") {
      // With * there must be a prefix, so the dot is part of the suffix
      let suffix = patternUnits.dropFirst(1)
      let prefixLength = hostUnits.count - suffix.count
      guard prefixLength >= 0, hostUnits.suffix(suffix.count).elementsEqual(suffix) else {
        return false
      }
      return !hostUnits[..<prefixLength].contains(dot)
    }
    return hostUnits == patternUnits
  }

  private static let sha256Prefix = "sha256/"
  private static let dot = UInt16(UInt8(ascii: "."))
}

extension CertificatePinner {
  /// The pinner of the app's own session: every host of `configs` with the pins valid at `now`, as
  /// nyx-android's `NetworkModule` builds the pinner of its OkHttp client.
  ///
  /// A configuration with no pin valid at `now` is left out, so its host falls back to the system
  /// trust store, and a security line says so: every pin has an activation and an expiration, and
  /// a device with a badly skewed clock, or a build that outlives its pins, would otherwise refuse
  /// every connection. ATS pins the same hosts whatever the clock says. A configuration whose pins
  /// expire within `AppConstants.Network.certificateWarningDays` days logs a warning.
  ///
  /// Android enforces these pins in release builds only; the app's pinner enforces them in every
  /// build, as ATS does (`docs/parity.md`).
  public static func app(
    configs: [CertificatePinningConfig] = CertificatePins.allConfigs(),
    now: Date = Date(),
    log: NyxLog = NyxLog(.network)
  ) -> CertificatePinner {
    var pinner = CertificatePinner()
    for config in configs {
      let valid = config.validPins(at: now)
      guard !valid.isEmpty else {
        log.security("Certificate pinning disabled for \(config.domain): empty valid pin set")
        continue
      }
      do {
        pinner = try pinner.adding(config.domain, pins: valid)
      } catch {
        log.security("Certificate pinning disabled for \(config.domain): \(error.caseName)")
        continue
      }
      if config.hasExpiringSoonPins(
        daysThreshold: AppConstants.Network.certificateWarningDays, now: now)
      {
        log.warning("Certificate pins for \(config.domain) are expiring soon")
      }
    }
    return pinner
  }
}

extension CertificatePinner.PinError {
  /// The case's name, for a log line.
  var caseName: String {
    switch self {
    case .unexpectedPattern: "unexpectedPattern"
    case .unsupportedHashAlgorithm: "unsupportedHashAlgorithm"
    case .invalidHash: "invalidHash"
    }
  }
}
