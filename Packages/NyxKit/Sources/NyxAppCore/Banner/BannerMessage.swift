import LocalAuthentication
import NyxDomain
import NyxFoundation
import NyxL10n

extension AppError {
  /// The banner text of this error: Android's `AppError.toBannerMessage()`. A message never shows
  /// as it is: some carry the data layer's diagnostics, so each case picks a fixed text, by the
  /// words of its message where Android does.
  public func toBannerMessage() -> BannerMessage {
    switch self {
    case .networkError:
      return .resource(.errorNoInternet)
    case .authenticationError(let message, _):
      if contains(message, "pin") { return .resource(.errorPinIncorrectRetry) }
      if contains(message, "biometric") { return .resource(.errorBiometricFailed) }
      return .resource(.errorAuthenticationFailedRetry)
    case .biometricError(_, let errorCode, _):
      return .resource(Self.biometricMessage(errorCode))
    case .databaseError:
      return .resource(.errorDatabaseSaveFailed)
    case .validationError(_, let messageKey, let field, _):
      return Self.validationMessage(messageKey: messageKey, field: field)
    case .cryptoError(let message, _):
      if contains(message, "DID") { return .resource(.errorCryptoIdentifierFailed) }
      if contains(message, "encrypt") { return .resource(.errorMessageEncryptFailed) }
      if contains(message, "decrypt") { return .resource(.errorMessageDecryptFailed) }
      return .resource(.errorCryptoFailed)
    case .messageError(let message, _):
      // "unpack" first: every unpack message also contains "pack".
      if contains(message, "unpack") { return .resource(.errorMessageDecryptFailed) }
      if contains(message, "pack") { return .resource(.errorMessageEncryptFailed) }
      if contains(message, "send") { return .resource(.errorMessageSendFailed) }
      return .resource(.errorMessageFailed)
    case .cameraError(let message, _):
      if contains(message, "hardware") { return .resource(.errorCameraUnavailable) }
      if contains(message, "permission") { return .resource(.errorCameraPermissionRequired) }
      if contains(message, "initialization") { return .resource(.errorCameraInitFailed) }
      if contains(message, "detection") { return .resource(.errorCameraDetectionFailed) }
      return .resource(.errorCameraGeneric)
    case .directoryUnavailable:
      return .resource(.whistlesErrorDirectoryUnavailable)
    case .directorySignatureInvalid:
      return .resource(.whistlesErrorSignatureInvalid)
    case .directoryExpired:
      return .resource(.whistlesErrorDirectoryExpired)
    case .directoryEntryChanged:
      return .resource(.whistlesErrorEntryChanged)
    case .organizationInactive:
      return .resource(.whistlesErrorOrgInactive)
    case .generalError:
      return .resource(.errorGeneralOperationFailed)
    case .actionFailed(_, let messageKey, _):
      return .resource(L10nKey(rawValue: messageKey) ?? .errorGeneralOperationFailed)
    case .unknownError:
      return .resource(.errorGeneralSomethingWrong)
    }
  }

  private func contains(_ message: String, _ word: String) -> Bool {
    KotlinText.containsIgnoringCase(message, word)
  }

  /// The text of a biometric failure by its `LAError.Code`, where Android reads the
  /// `BiometricPrompt` code. iOS has no counterpart of `ERROR_LOCKOUT_PERMANENT`: its lockout ends
  /// with the passcode, which `biometryLockout` covers.
  private static func biometricMessage(_ errorCode: Int?) -> L10nKey {
    switch errorCode.flatMap(LAError.Code.init(rawValue:)) {
    case .biometryNotAvailable: .errorBiometricHardwareUnavailable
    case .biometryNotEnrolled: .errorBiometricNoneEnrolled
    case .userCancel: .errorBiometricCancelled
    case .biometryLockout: .errorBiometricLockout
    default: .errorBiometricError
    }
  }

  /// The text of a validation failure: the one `ValidationRules` chose, with its number, or else
  /// the one of its field.
  private static func validationMessage(messageKey: String?, field: String?) -> BannerMessage {
    if let messageKey, let key = L10nKey(rawValue: messageKey) {
      return .resource(key, formatArgs: validationFormatArgs(key))
    }
    switch field {
    case "pin":
      return .resource(.errorPinInvalidLength, formatArgs: [AppConstants.Security.pinLength])
    case "displayName": return .resource(.errorDisplayNameRequired)
    default: return .resource(.errorInvalidInput)
    }
  }

  private static func validationFormatArgs(_ key: L10nKey) -> [Int] {
    switch key {
    case .errorPinInvalidLength: [AppConstants.Security.pinLength]
    case .errorDisplayNameTooShort: [AppConstants.Validation.minDisplayNameLength]
    case .errorDisplayNameTooLong: [AppConstants.Validation.maxDisplayNameLength]
    default: []
    }
  }
}
