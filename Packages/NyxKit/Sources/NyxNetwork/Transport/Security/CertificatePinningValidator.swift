import Foundation
import NyxFoundation

/// Checks the app's pin configuration (`CertificatePins`): the port of nyx-android's
/// `data/network/security/CertificatePinningValidator.kt`, which the app runs at start in debug
/// builds.
///
/// Android's `testConnection`, which opens a connection to a URL and reads the pins of its chain,
/// is not ported: nothing calls it, and the pins of a chain are `SubjectPublicKeyInfo.pin(of:)`.
public struct CertificatePinningValidator: Sendable {
  /// The outcome for every configuration.
  public struct ValidationResult: Sendable, Equatable {
    /// True when every configuration is valid.
    public let isValid: Bool

    /// The outcome per configuration, in the order of `CertificatePins.allConfigs()`.
    public let domainResults: [DomainValidationResult]
  }

  /// The outcome for one configuration.
  public struct DomainValidationResult: Sendable, Equatable {
    /// The configuration's host pattern.
    public let domain: String

    /// True when there are no errors; warnings do not count.
    public let isValid: Bool

    /// What makes the configuration unusable, in Android's words.
    public let errors: [String]

    /// What deserves attention, in Android's words.
    public let warnings: [String]
  }

  private let log: NyxLog

  public init() {
    self.init(log: NyxLog(.network))
  }

  init(log: NyxLog) {
    self.log = log
  }

  /// Checks every configuration of `configs` at `now`, and logs each outcome: a debug line for a
  /// valid one, an error with its errors for one that is not.
  public func validatePinConfiguration(
    _ configs: [CertificatePinningConfig] = CertificatePins.allConfigs(),
    now: Date = Date()
  ) -> ValidationResult {
    let results = configs.map { config in
      let result = validateDomainConfig(config, now: now)
      if result.isValid {
        log.debug("Certificate pinning valid for \(config.domain)")
      } else {
        // Kotlin's List.toString
        let errors = "[" + result.errors.joined(separator: ", ") + "]"
        log.error("Certificate pinning INVALID for \(config.domain): \(errors)")
      }
      return result
    }
    return ValidationResult(isValid: results.allSatisfy(\.isValid), domainResults: results)
  }

  /// The errors and warnings of `config` at `now`.
  func validateDomainConfig(
    _ config: CertificatePinningConfig,
    now: Date
  ) -> DomainValidationResult {
    var errors: [String] = []
    var warnings: [String] = []
    let warningDays = AppConstants.Network.certificateWarningDays
    let minimumPins = AppConstants.Network.maxCertificatePins

    if config.pins.isEmpty {
      errors.append("No certificate pins configured")
    }
    if config.validPins(at: now).isEmpty {
      errors.append("No valid certificate pins for current date")
    }
    if config.hasExpiringSoonPins(daysThreshold: warningDays, now: now) {
      warnings.append("Certificate pins expiring within \(warningDays) days")
    }
    for pin in config.pins where !Self.isValidPinFormat(pin.pin) {
      errors.append("Invalid pin format: \(pin.pin)")
    }
    if config.pins.count < minimumPins {
      warnings.append(
        "Only \(config.pins.count) pin(s) configured. Best practice is to have at least "
          + "\(minimumPins) pins."
      )
    }
    return DomainValidationResult(
      domain: config.domain, isValid: errors.isEmpty, errors: errors, warnings: warnings)
  }

  /// True for `sha256/` and 44 characters ending in `=`, in UTF-16 code units as Kotlin counts
  /// them: the shape of a base64 SHA-256, which the check does not decode.
  static func isValidPinFormat(_ pin: String) -> Bool {
    pin.utf16.starts(with: "sha256/".utf16)
      && pin.utf16.count == AppConstants.Network.certificatePinLength
      && pin.utf16.last == UInt16(UInt8(ascii: "="))
  }
}
