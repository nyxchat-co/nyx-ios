/// The errors of the app's domain: the port of nyx-android's sealed class `AppError`
/// (`domain/model/AppError.kt`), one case per subclass, with the same default messages.
///
/// The message is a developer's description for the log, not text for the user: a screen says
/// what failed through its own string. `NyxLog` writes an `AppError` as the Android class name of
/// its kind and its message, sanitized (`NetworkError: Network connection error`).
public enum AppError: Error, Sendable {
  /// A network failure.
  case networkError(message: String = "Network connection error", cause: (any Error)? = nil)

  case authenticationError(message: String = "Authentication failed", cause: (any Error)? = nil)

  /// A biometric authentication failure, with the platform's error code (an `LAError.Code` raw
  /// value on iOS).
  case biometricError(
    message: String = "Biometric authentication failed",
    errorCode: Int? = nil,
    cause: (any Error)? = nil
  )

  case databaseError(message: String = "Database operation failed", cause: (any Error)? = nil)

  /// An input that failed validation. `messageKey` names the string that says why: the Android
  /// string resource name, which is the raw value of its `L10nKey`. `field` names the input.
  case validationError(
    message: String = "Validation failed",
    messageKey: String? = nil,
    field: String? = nil,
    cause: (any Error)? = nil
  )

  case cryptoError(message: String = "Cryptographic operation failed", cause: (any Error)? = nil)

  case messageError(message: String = "Message operation failed", cause: (any Error)? = nil)

  case cameraError(message: String = "Camera operation failed", cause: (any Error)? = nil)

  /// An error that fits no other case.
  case generalError(message: String = "Operation failed", cause: (any Error)? = nil)

  /// The signed organisation directory could not be reached, or the mediator answered with
  /// something other than a usable document (network failure, 5xx, 404, unreadable body).
  ///
  /// Distinct from `directorySignatureInvalid`: this one is retryable and says nothing about
  /// whether the data received can be trusted.
  case directoryUnavailable(
    message: String = "Organisation directory is unavailable",
    cause: (any Error)? = nil
  )

  /// A directory document arrived but did not verify: an unknown `sig.key_id`, an algorithm other
  /// than Ed25519, a signature that does not check out, a non-integral number, or a field that
  /// fails its shape rule.
  ///
  /// `docs/protocols/whistles.md`, "Signed directory" rejects such a document as a whole, nothing
  /// from it rendered or cached, so this is a hard stop, never a retry.
  case directorySignatureInvalid(
    message: String = "Organisation directory signature is invalid",
    cause: (any Error)? = nil
  )

  /// A directory document verified but is past its signed `expires_at`. Nothing is forged: either
  /// the signer has not published a newer document, or the device clock is ahead. New whistles are
  /// refused until a newer document arrives; the cached list stays readable.
  case directoryExpired(
    message: String = "Organisation directory has expired",
    cause: (any Error)? = nil
  )

  /// The organisation's directory entry now carries a different opener DID than the entry the user
  /// read. The send was refused; the user has to see the fresh entry before deciding again.
  ///
  /// Distinct from `directorySignatureInvalid`: the document verified, so nothing is forged, and
  /// the way out is to refresh the entry, not to give up on the directory.
  case directoryEntryChanged(
    message: String = "Organisation entry changed since it was read",
    cause: (any Error)? = nil
  )

  /// The organisation verified but is not accepting whistles (`active == false`).
  ///
  /// Checked right before a whistle opens (`docs/protocols/whistles.md`, "Signed directory"), so a
  /// directory entry cached while the organisation was still open cannot be used against it.
  case organizationInactive(
    message: String = "Organisation is not accepting whistles",
    cause: (any Error)? = nil
  )

  /// An action that failed for a reason the person can read. `messageKey` names the string of the
  /// banner: the Android string resource name, which is the raw value of its `L10nKey`.
  case actionFailed(
    message: String = "Action failed", messageKey: String, cause: (any Error)? = nil)

  case unknownError(message: String = "An unknown error occurred", cause: (any Error)? = nil)

  /// The case of an error without its values, named as the Android subclass is.
  public enum Kind: String, CaseIterable, Sendable {
    case networkError = "NetworkError"
    case authenticationError = "AuthenticationError"
    case biometricError = "BiometricError"
    case databaseError = "DatabaseError"
    case validationError = "ValidationError"
    case cryptoError = "CryptoError"
    case messageError = "MessageError"
    case cameraError = "CameraError"
    case generalError = "GeneralError"
    case directoryUnavailable = "DirectoryUnavailable"
    case directorySignatureInvalid = "DirectorySignatureInvalid"
    case directoryExpired = "DirectoryExpired"
    case directoryEntryChanged = "DirectoryEntryChanged"
    case organizationInactive = "OrganizationInactive"
    case actionFailed = "ActionFailed"
    case unknownError = "UnknownError"
  }

  /// The case of this error.
  public var kind: Kind {
    switch self {
    case .networkError: .networkError
    case .authenticationError: .authenticationError
    case .biometricError: .biometricError
    case .databaseError: .databaseError
    case .validationError: .validationError
    case .cryptoError: .cryptoError
    case .messageError: .messageError
    case .cameraError: .cameraError
    case .generalError: .generalError
    case .directoryUnavailable: .directoryUnavailable
    case .directorySignatureInvalid: .directorySignatureInvalid
    case .directoryExpired: .directoryExpired
    case .directoryEntryChanged: .directoryEntryChanged
    case .organizationInactive: .organizationInactive
    case .actionFailed: .actionFailed
    case .unknownError: .unknownError
    }
  }

  /// The developer's description of the error.
  public var message: String {
    switch self {
    case .networkError(let message, _), .authenticationError(let message, _),
      .biometricError(let message, _, _), .databaseError(let message, _),
      .validationError(let message, _, _, _), .cryptoError(let message, _),
      .messageError(let message, _), .cameraError(let message, _),
      .generalError(let message, _), .directoryUnavailable(let message, _),
      .directorySignatureInvalid(let message, _), .directoryExpired(let message, _),
      .directoryEntryChanged(let message, _),
      .organizationInactive(let message, _), .actionFailed(let message, _, _),
      .unknownError(let message, _):
      message
    }
  }

  /// The error this one was raised for, if any.
  public var cause: (any Error)? {
    switch self {
    case .networkError(_, let cause), .authenticationError(_, let cause),
      .biometricError(_, _, let cause), .databaseError(_, let cause),
      .validationError(_, _, _, let cause), .cryptoError(_, let cause),
      .messageError(_, let cause), .cameraError(_, let cause),
      .generalError(_, let cause), .directoryUnavailable(_, let cause),
      .directorySignatureInvalid(_, let cause), .directoryExpired(_, let cause),
      .directoryEntryChanged(_, let cause),
      .organizationInactive(_, let cause), .actionFailed(_, _, let cause),
      .unknownError(_, let cause):
      cause
    }
  }
}
