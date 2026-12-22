import Testing

@testable import NyxFoundation

/// `AppError` and `AppResult`, against nyx-android's `AppError` and `Result`.
struct AppErrorTests {
  @Test("gives every case the default message of its Android subclass")
  func defaultMessages() {
    let errors: [AppError] = [
      .networkError(), .authenticationError(), .biometricError(), .databaseError(),
      .validationError(), .cryptoError(), .messageError(), .cameraError(), .generalError(),
      .directoryUnavailable(), .directorySignatureInvalid(), .directoryExpired(),
      .directoryEntryChanged(),
      .organizationInactive(), .actionFailed(messageKey: "error_needs_connection"),
      .unknownError(),
    ]

    #expect(errors.map(\.kind) == AppError.Kind.allCases)
    #expect(
      errors.map(\.message) == [
        "Network connection error",
        "Authentication failed",
        "Biometric authentication failed",
        "Database operation failed",
        "Validation failed",
        "Cryptographic operation failed",
        "Message operation failed",
        "Camera operation failed",
        "Operation failed",
        "Organisation directory is unavailable",
        "Organisation directory signature is invalid",
        "Organisation directory has expired",
        "Organisation entry changed since it was read",
        "Organisation is not accepting whistles",
        "Action failed",
        "An unknown error occurred",
      ]
    )
    #expect(errors.allSatisfy { $0.cause == nil })
  }

  @Test("names each kind as its Android subclass")
  func kindNames() {
    #expect(
      AppError.Kind.allCases.map(\.rawValue) == [
        "NetworkError", "AuthenticationError", "BiometricError", "DatabaseError",
        "ValidationError", "CryptoError", "MessageError", "CameraError", "GeneralError",
        "DirectoryUnavailable", "DirectorySignatureInvalid", "DirectoryExpired",
        "DirectoryEntryChanged",
        "OrganizationInactive", "ActionFailed", "UnknownError",
      ]
    )
  }

  @Test("carries its message, cause and the values of its case")
  func carriesValues() throws {
    let cause = IllegalStateException("socket closed")
    let network = AppError.networkError(message: "Mediator did not ACK", cause: cause)
    #expect(network.message == "Mediator did not ACK")
    #expect(try #require(network.cause as? IllegalStateException).description == "socket closed")

    let validation = AppError.validationError(messageKey: "error_pin_required", field: "pin")
    guard case .validationError(let message, let messageKey, let field, nil) = validation else {
      Issue.record("not a validation error: \(validation)")
      return
    }
    #expect(message == "Validation failed")
    #expect(messageKey == "error_pin_required")
    #expect(field == "pin")

    guard case .biometricError(_, let errorCode, _) = AppError.biometricError(errorCode: -2) else {
      Issue.record("not a biometric error")
      return
    }
    #expect(errorCode == -2)
  }

  @Test("throws and catches as an Error")
  func throwsAsError() {
    #expect(throws: AppError.self) { throw AppError.databaseError() }
  }
}

struct AppResultTests {
  @Test("runs only the callback of its own state, and hands itself back for chaining")
  func callbacks() {
    var seen: [String] = []
    let results: [AppResult<Int>] = [.success(1), .error(.networkError()), .loading]

    for result in results {
      result
        .onSuccess { seen.append("success \($0)") }
        .onError { seen.append("error \($0.kind.rawValue)") }
    }

    #expect(seen == ["success 1", "error NetworkError"])
  }

  @Test("maps a success, and passes a failure and loading on as they are")
  func map() {
    let success = AppResult.success(2).map { $0 * 10 }
    let failure = AppResult<Int>.error(.messageError()).map { $0 * 10 }
    let loading = AppResult<Int>.loading.map { $0 * 10 }

    #expect(success.value == 20)
    guard case .error(let error) = failure else {
      Issue.record("not an error: \(failure)")
      return
    }
    #expect(error.kind == .messageError)
    guard case .loading = loading else {
      Issue.record("not loading: \(loading)")
      return
    }
  }

  @Test("gives the value of a success only, or the default")
  func values() {
    #expect(AppResult.success("a").value == "a")
    #expect(AppResult<String>.error(.generalError()).value == nil)
    #expect(AppResult<String>.loading.value == nil)
    #expect(AppResult.success("a").value(or: "b") == "a")
    #expect(AppResult<String>.error(.generalError()).value(or: "b") == "b")
    #expect(AppResult<String>.loading.value(or: "b") == "b")
    // A success whose value is nil keeps it, as getOrDefault does
    #expect(AppResult<String?>.success(nil).value(or: "b") == nil)
  }

  @Test("passes on what a callback throws")
  func passesOnThrows() {
    #expect(throws: IllegalStateException.self) {
      try AppResult.success(1).onSuccess { _ in throw IllegalStateException("bad") }
    }
    #expect(throws: IllegalStateException.self) {
      try AppResult.success(1).map { _ -> Int in throw IllegalStateException("bad") }
    }
  }

  @Test("throws the cancellation an error is caused by, and passes every other result on")
  func rethrowingCancellation() throws {
    #expect(throws: CancellationError.self) {
      try AppResult<Int>.error(.generalError(message: "Failed: null", cause: CancellationError()))
        .rethrowingCancellation()
    }
    #expect(throws: CancellationError.self) {
      try AppResult<Int>.error(.databaseError(cause: CancellationError())).rethrowingCancellation()
    }

    #expect(try AppResult.success(1).rethrowingCancellation().value == 1)
    let otherCause = try AppResult<Int>.error(
      .generalError(message: "bad", cause: IllegalStateException("bad"))
    ).rethrowingCancellation()
    guard case .error(let error) = otherCause else {
      Issue.record("not an error: \(otherCause)")
      return
    }
    #expect(error.message == "bad")
    let noCause = try AppResult<Int>.error(.networkError()).rethrowingCancellation()
    guard case .error = noCause else {
      Issue.record("not an error: \(noCause)")
      return
    }
    guard case .loading = try AppResult<Int>.loading.rethrowingCancellation() else {
      Issue.record("not loading")
      return
    }
  }
}
