import NyxL10n

/// Why the two entries of a new secret code were not saved.
public enum SecretCodeError: Sendable, Hashable, CaseIterable {
  /// Not four to eight digits.
  case invalid
  /// The second entry differs from the first.
  case mismatch
  /// The code could not be written.
  case failed
  /// The code could not be removed.
  case removeFailed

  /// The message the form shows.
  public var messageKey: L10nKey {
    switch self {
    case .invalid: .secretCodeErrorInvalid
    case .mismatch: .secretCodeErrorMismatch
    case .failed: .secretCodeErrorFailed
    case .removeFailed: .secretCodeErrorRemoveFailed
    }
  }
}
