import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The use cases of the duress PIN: set, turn off and ask. Ported from nyx-android's
/// `DuressPinUseCasesTest`.
@Suite(.timeLimit(.minutes(1)))
struct DuressPinUseCasesTests {
  private let repository = FakeSecurityRepository()
  private let current = "246810"

  private func set(_ duress: String, current: String? = nil) async throws
    -> SetDuressPinUseCase.Result
  {
    try await SetDuressPinUseCase(securityRepository: repository)(
      .init(currentPin: current ?? self.current, duressPin: duress))
  }

  // MARK: SetDuressPinUseCase

  @Test("hands a valid duress PIN to the repository")
  func sets() async throws {
    #expect(try await set("135791") == .success)
    #expect(repository.calls == [.setDuressPin(currentPin: current, duressPin: "135791")])
  }

  @Test("refuses a duress PIN the policy does not take, before any check of the PIN")
  func invalidDuress() async throws {
    #expect(try await set("1234") == .invalidPin)
    #expect(try await set("") == .invalidPin)
    #expect(
      repository.calls.allSatisfy { $0 != .setDuressPin(currentPin: current, duressPin: "1234") })
    #expect(!repository.calls.contains { if case .setDuressPin = $0 { true } else { false } })
  }

  @Test("refuses the PIN itself without an attempt")
  func samePin() async throws {
    #expect(try await set(current) == .sameAsPin)
    #expect(!repository.calls.contains { if case .setDuressPin = $0 { true } else { false } })
  }

  @Test("answers what the repository found of the PIN and the duress PIN")
  func answers() async throws {
    repository.stubDuressChange(.success(.incorrectCurrent))
    #expect(try await set("135791") == .incorrectCurrentPin)
    repository.stubDuressChange(.success(.sameAsPin))
    #expect(try await set("135791") == .sameAsPin)
    repository.stubDuressChange(.success(.invalid))
    #expect(try await set("135791") == .invalidPin)
  }

  @Test("answers a generic error that leaks nothing, and hands cancellation on")
  func failures() async throws {
    repository.stubDuressChange(.failure(AppError.cryptoError(message: "vault \(current)")))
    #expect(try await set("135791") == .error(message: "Failed to set the duress PIN"))

    repository.stubDuressChange(.failure(CancellationError()))
    await #expect(throws: CancellationError.self) { try await set("135791") }
  }

  @Test("describes its parameters by length only")
  func paramsDescription() {
    let params = SetDuressPinUseCase.Params(currentPin: "246810", duressPin: "135791")

    #expect(!"\(params)".contains("246810"))
    #expect(!String(reflecting: params).contains("135791"))
    #expect("\(params)".contains("6 characters"))
  }

  // MARK: ClearDuressPinUseCase

  @Test("turns the duress PIN off through the repository")
  func clears() async throws {
    let result = try await ClearDuressPinUseCase(securityRepository: repository)(
      .init(currentPin: current))

    #expect(result == .success)
    #expect(repository.calls == [.clearDuressPin(currentPin: current)])
  }

  @Test("answers a wrong current PIN, a failure and a cancellation")
  func clearFailures() async throws {
    let useCase = ClearDuressPinUseCase(securityRepository: repository)

    repository.stubDuressChange(.success(.incorrectCurrent))
    #expect(try await useCase(.init(currentPin: current)) == .incorrectCurrentPin)

    // Not answers to a clear
    repository.stubDuressChange(.success(.sameAsPin))
    #expect(
      try await useCase(.init(currentPin: current))
        == .error(message: "Failed to turn off the duress PIN"))

    repository.stubDuressChange(.failure(StubError()))
    #expect(
      try await useCase(.init(currentPin: current))
        == .error(message: "Failed to turn off the duress PIN"))

    repository.stubDuressChange(.failure(CancellationError()))
    await #expect(throws: CancellationError.self) {
      try await useCase(.init(currentPin: current))
    }
  }

  // MARK: GetDuressPinStatusUseCase

  @Test("asks the repository whether a duress PIN is set")
  func status() async throws {
    let useCase = GetDuressPinStatusUseCase(securityRepository: repository)

    #expect(try await useCase() == false)
    repository.stubDuressPinSet(.success(true))
    #expect(try await useCase() == true)
    #expect(repository.calls == [.isDuressPinSet, .isDuressPinSet])
  }
}

private struct StubError: Error {}
