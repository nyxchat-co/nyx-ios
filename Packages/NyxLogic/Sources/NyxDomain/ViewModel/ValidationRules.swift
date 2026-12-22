import NyxFoundation

/// What a validation rule found: nyx-android's `ui/validation/ValidationRules.kt`
/// `ValidationResult`.
public enum ValidationResult: Sendable {
  case valid
  /// Invalid, with the validation error that says why: always an `AppError.validationError`.
  case invalid(AppError)

  /// The validation error of an invalid result, nil for a valid one.
  public var errorOrNull: AppError? {
    switch self {
    case .valid: nil
    case .invalid(let error): error
    }
  }
}

/// The input rules the screens check before they call a use case.
///
/// Only the PIN rule is here: Android's `validateDisplayName` and `validateMessage` have no caller.
public enum ValidationRules {
  /// The length of the PIN, `AppConstants.Security.pinLength`, for the feature modules, which see
  /// NyxDomain but not NyxFoundation.
  public static let pinLength = AppConstants.Security.pinLength

  /// Checks `pin` against `PinPolicy`, as Android does: not empty, and a PIN the policy accepts.
  /// Each failure names its string by `messageKey` and the field `"pin"`.
  public static func validatePin(_ pin: String) -> ValidationResult {
    if pin.isEmpty {
      return .invalid(.validationError(messageKey: "error_pin_required", field: "pin"))
    }
    if !PinPolicy.isValid(pin) {
      return .invalid(.validationError(messageKey: "error_pin_invalid_length", field: "pin"))
    }
    return .valid
  }
}
