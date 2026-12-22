import LocalAuthentication
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// nyx-android's `ErrorMessageConverterTest` but its three `toAppError` tests, which
/// `BaseViewModelTests` port, and `BannerMessageResolveTest`. The biometric codes are
/// `LAError.Code`s where Android's are `BiometricPrompt`'s.
struct ErrorMessageConverterTests {
  @Test("should map a network error to the no internet message")
  func network() {
    expectMessage(.errorNoInternet, AppError.networkError())
  }

  @Test("should map authentication errors by what failed")
  func authentication() {
    expectMessage(.errorPinIncorrectRetry, .authenticationError(message: "Invalid PIN"))
    expectMessage(.errorBiometricFailed, .authenticationError(message: "Biometric check failed"))
    expectMessage(
      .errorAuthenticationFailedRetry, .authenticationError(message: "Session rejected"))
  }

  /// iOS has no permanent lockout code: `biometryLockout` ends with the passcode.
  @Test("should map each biometric prompt code to its own message")
  func biometricCodes() {
    expectMessage(.errorBiometricHardwareUnavailable, biometric(.biometryNotAvailable))
    expectMessage(.errorBiometricNoneEnrolled, biometric(.biometryNotEnrolled))
    expectMessage(.errorBiometricCancelled, biometric(.userCancel))
    expectMessage(.errorBiometricLockout, biometric(.biometryLockout))
  }

  @Test("should fall back to error_biometric_error for an unknown biometric code")
  func biometricFallback() {
    expectMessage(.errorBiometricError, biometric(.passcodeNotSet))
    expectMessage(.errorBiometricError, .biometricError(message: "Sensor said no"))
  }

  @Test("should word an action refused for want of a connection as the needs-a-connection message")
  func needsConnection() {
    expectMessage(.errorNeedsConnection, RequireConnectionUseCase.needsConnection)
  }

  @Test("should map a database error to the save failed message")
  func database() {
    expectMessage(.errorDatabaseSaveFailed, .databaseError())
  }

  /// iOS's `ValidationRules` has `validatePin` only; the display name and message failures are
  /// the errors Android's rules build.
  @Test("should prefer the message ValidationRules chose and fill in its number")
  func validationMessageKey() {
    expectMessage(
      .errorPinInvalidLength, invalid(ValidationRules.validatePin("12")),
      [AppConstants.Security.pinLength])
    expectMessage(.errorPinRequired, invalid(ValidationRules.validatePin("")))
    // A PIN is six digits: a letter fails as a PIN of the wrong shape does
    expectMessage(
      .errorPinInvalidLength, invalid(ValidationRules.validatePin("12345a")),
      [AppConstants.Security.pinLength])
    expectMessage(
      .errorDisplayNameTooShort,
      .validationError(messageKey: "error_display_name_too_short", field: "displayName"),
      [AppConstants.Validation.minDisplayNameLength])
    expectMessage(
      .errorDisplayNameTooLong,
      .validationError(messageKey: "error_display_name_too_long", field: "displayName"),
      [AppConstants.Validation.maxDisplayNameLength])
    expectMessage(
      .errorMessageEmpty, .validationError(messageKey: "error_message_empty", field: "message"))
  }

  @Test("should map a validation error without a message id by its field")
  func validationField() {
    expectMessage(
      .errorPinInvalidLength, .validationError(field: "pin"), [AppConstants.Security.pinLength])
    expectMessage(.errorDisplayNameRequired, .validationError(field: "displayName"))
  }

  @Test("should fall back to error_invalid_input for an unknown validation field")
  func validationFallback() {
    expectMessage(.errorInvalidInput, .validationError(message: "Conversation ID is required"))
    expectMessage(
      .errorInvalidInput,
      .validationError(message: "Organisation id has the wrong shape", field: "orgId"))
  }

  @Test("should map crypto errors by the operation that failed")
  func crypto() {
    expectMessage(
      .errorCryptoIdentifierFailed, .cryptoError(message: "Could not generate a whistle DID"))
    expectMessage(.errorMessageEncryptFailed, .cryptoError(message: "Message encryption failed: x"))
    expectMessage(.errorMessageDecryptFailed, .cryptoError(message: "Message decryption failed: x"))
    expectMessage(.errorCryptoFailed, .cryptoError())
  }

  @Test("should map an unpack failure to the decrypt message")
  func unpack() {
    #expect(L10nKey.errorMessageEncryptFailed != .errorMessageDecryptFailed)
    expectMessage(.errorMessageDecryptFailed, .messageError(message: "Failed to unpack message"))
    expectMessage(.errorMessageEncryptFailed, .messageError(message: "Failed to pack message"))
  }

  @Test("should map the remaining message errors")
  func remainingMessageErrors() {
    expectMessage(.errorMessageSendFailed, .messageError(message: "Could not send the reply"))
    expectMessage(.errorMessageFailed, .messageError(message: "Could not open the whistle"))
  }

  @Test("should map camera errors by what failed")
  func camera() {
    expectMessage(.errorCameraUnavailable, .cameraError(message: "No camera hardware"))
    expectMessage(.errorCameraPermissionRequired, .cameraError(message: "Permission denied"))
    expectMessage(.errorCameraInitFailed, .cameraError(message: "Camera initialization failed"))
    expectMessage(.errorCameraDetectionFailed, .cameraError(message: "Barcode detection failed"))
    expectMessage(.errorCameraGeneric, .cameraError())
  }

  @Test("should map the whistle directory errors to the whistles strings")
  func directory() {
    expectMessage(.whistlesErrorDirectoryUnavailable, .directoryUnavailable())
    expectMessage(.whistlesErrorSignatureInvalid, .directorySignatureInvalid())
    expectMessage(.whistlesErrorDirectoryExpired, .directoryExpired())
    expectMessage(.whistlesErrorEntryChanged, .directoryEntryChanged())
    expectMessage(.whistlesErrorOrgInactive, .organizationInactive())
  }

  @Test("should never surface a raw GeneralError message")
  func general() {
    expectMessage(.errorGeneralOperationFailed, .generalError(message: "Internal state 0x2A"))
    expectMessage(.errorGeneralOperationFailed, .generalError(message: ""))
  }

  @Test("should map an unknown error to the something went wrong message")
  func unknown() {
    expectMessage(.errorGeneralSomethingWrong, .unknownError(message: "boom"))
  }

  @Test("should map a frame refused as too large to the message too long text")
  func frameTooLarge() {
    // A frame the socket write refused for its size.
    let converted = FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432).toAppError()

    // It says why, rather than "Something went wrong".
    #expect(converted.kind == .validationError)
    expectMessage(.errorMessageTooLong, converted)
  }

  // MARK: - BannerMessageResolveTest

  @Test("should fill the format args into the resolved string")
  func resolveFillsArguments() {
    let message = BannerMessage.resource(
      .errorPinInvalidLength, formatArgs: [AppConstants.Security.pinLength])

    #expect(
      message.resolve() == L10n.string(.errorPinInvalidLength, AppConstants.Security.pinLength))
    #expect(message.resolve().contains("\(AppConstants.Security.pinLength)"))
  }

  private func expectMessage(
    _ key: L10nKey, _ error: AppError, _ args: [Int] = [],
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(
      error.toBannerMessage() == .resource(key, formatArgs: args), sourceLocation: sourceLocation)
  }

  private func biometric(_ code: LAError.Code) -> AppError {
    .biometricError(errorCode: code.rawValue)
  }

  private func invalid(_ result: ValidationResult) -> AppError {
    guard case .invalid(let error) = result else {
      Issue.record("valid")
      return .unknownError()
    }
    return error
  }
}

/// The banner the root shows, and how long an error stays: the banner half of nyx-android's
/// `AppViewModel` and `AppContent`, which `AppViewModelTest` does not test.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AppBannerTests {
  @Test("should show an error, then the connection strip, then the clock")
  func precedence() {
    let error = BannerMessage.resource(.errorGeneralSomethingWrong)
    func banner(
      _ errorMessage: BannerMessage?, _ connection: ConnectionIndicator, clock: Bool
    ) -> AppBanner? {
      AppBanner.current(errorMessage: errorMessage, connection: connection, isClockFault: clock)
    }

    #expect(banner(error, .waitingForNetwork, clock: true) == .error(error))
    #expect(banner(nil, .waitingForNetwork, clock: true) == .connection(.waitingForNetwork))
    #expect(banner(nil, .connecting, clock: false) == .connection(.connecting))
    #expect(banner(nil, .hidden, clock: true) == .clockFault)
    #expect(banner(nil, .hidden, clock: false) == nil)
  }

  @Test(
    "should word the connection strip by the indicator and the main Tor notice",
    arguments: [
      (ConnectionIndicator.hidden, MainTorNotice?.none, ConnectionStrip?.none),
      (.hidden, .connecting, nil),
      (.waitingForNetwork, .stalled, .waitingForNetwork),
      (.connecting, nil, .connecting),
      (.connecting, .connecting, .mainTorConnecting),
      (.connecting, .bridging, .mainTorBridging),
      (.connecting, .stalled, .mainTorStalled),
    ])
  func stripWording(
    indicator: ConnectionIndicator, notice: MainTorNotice?, strip: ConnectionStrip?
  ) {
    #expect(ConnectionStrip(indicator, mainTorNotice: notice) == strip)
    #expect(strip?.offersTorSettings ?? false == (strip == .mainTorStalled))
  }

  @Test("should show the clock banner while a frame cannot open and take it down once one does")
  func followsClockFault() async {
    let (faults, fault) = AsyncStream.makeStream(of: Bool.self)
    let viewModel = AppBannerViewModel(
      errorHandler: ErrorHandlerImpl(), qrErrorProvider: RecordingQrErrorProvider(),
      observeConnection: { AsyncStream { $0.yield(.hidden) } },
      observeClockFault: { faults }, clock: TestClock())
    let collector = Task { await viewModel.collectStatus() }

    fault.yield(true)
    #expect(await waitUntil { viewModel.banner == .clockFault })

    fault.yield(false)
    #expect(await waitUntil { viewModel.banner == nil })
    collector.cancel()
  }

  @Test("should show a handled error and take it down after three seconds")
  func errorTimesOut() async {
    let clock = TestClock()
    let errors = ErrorHandlerImpl()
    let viewModel = AppBannerViewModel(
      errorHandler: errors, qrErrorProvider: RecordingQrErrorProvider(),
      observeConnection: { AsyncStream { $0.yield(.hidden) } },
      clock: clock)
    viewModel.start()

    errors.handleError(AppError.networkError())

    #expect(await waitUntil { viewModel.errorMessage == .resource(.errorNoInternet) })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .milliseconds(2_999))
    #expect(viewModel.errorMessage != nil)
    clock.advance(by: .milliseconds(1))
    #expect(await waitUntil { viewModel.errorMessage == nil })
  }

  @Test("should keep an error with an action for eight seconds and run its action once on a tap")
  func errorWithAction() async {
    let clock = TestClock()
    let errors = ErrorHandlerImpl()
    let viewModel = AppBannerViewModel(
      errorHandler: errors, qrErrorProvider: RecordingQrErrorProvider(),
      observeConnection: { AsyncStream { $0.yield(.hidden) } },
      clock: clock)
    viewModel.start()
    var retries = 0

    errors.handleError(
      AppError.networkError(), actionLabel: "Retry", action: { retries += 1 })

    #expect(await waitUntil { viewModel.errorAction?.label == "Retry" })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(7))
    #expect(viewModel.errorMessage != nil)

    viewModel.onErrorActionClicked()

    #expect(retries == 1)
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.errorAction == nil)
    clock.advance(by: .seconds(1))
    viewModel.onErrorActionClicked()
    #expect(retries == 1)
  }

  @Test("should not let the wait of an earlier error end a later one")
  func laterErrorKeepsItsWait() async {
    let clock = TestClock()
    let errors = ErrorHandlerImpl()
    let viewModel = AppBannerViewModel(
      errorHandler: errors, qrErrorProvider: RecordingQrErrorProvider(),
      observeConnection: { AsyncStream { $0.yield(.hidden) } },
      clock: clock)
    viewModel.start()

    errors.handleError(AppError.networkError())
    #expect(await waitUntil { viewModel.errorMessage == .resource(.errorNoInternet) })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(2))
    errors.handleError(AppError.databaseError())
    #expect(await waitUntil { viewModel.errorMessage == .resource(.errorDatabaseSaveFailed) })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(2))

    #expect(viewModel.errorMessage == .resource(.errorDatabaseSaveFailed))
  }

  @Test("should show a QR error's message as it came")
  func qrErrorText() async {
    let qrErrors = RecordingQrErrorProvider()
    let viewModel = AppBannerViewModel(
      errorHandler: ErrorHandlerImpl(), qrErrorProvider: qrErrors,
      observeConnection: { AsyncStream { $0.yield(.hidden) } },
      clock: TestClock())
    viewModel.start()

    qrErrors.showQrError(.resource(.inviteErrorQrGenerationFailed, formatArgs: [3]))

    #expect(
      await waitUntil {
        viewModel.errorMessage == .resource(.inviteErrorQrGenerationFailed, formatArgs: [3])
      })
  }

  @Test("should follow the connection strip while collected")
  func followsStatus() async {
    let (indicators, indicator) = AsyncStream.makeStream(of: ConnectionIndicator.self)
    let viewModel = AppBannerViewModel(
      errorHandler: ErrorHandlerImpl(), qrErrorProvider: RecordingQrErrorProvider(),
      observeConnection: { indicators }, clock: TestClock())
    let collector = Task { await viewModel.collectStatus() }

    indicator.yield(.waitingForNetwork)

    #expect(await waitUntil { viewModel.connection == .waitingForNetwork })
    #expect(viewModel.banner == .connection(.waitingForNetwork))
    collector.cancel()
  }
}
