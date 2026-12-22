import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxSecurity

/// NyxDomain's `SetupPinUseCase` over the production `KeyVault`: the PIN is checked, then turned
/// into the key vault the unlock and change-PIN paths of `SecurityRepositoryImpl` check against,
/// only its marker record is stored, and failures are error results. Ported from nyx-android's
/// `SetupPinUseCaseTest`.
///
/// Here rather than in NyxDomainTests because the oracle is NyxSecurity's `KeyVault`, as Android's
/// test runs the production vault; its PIN key is an `InMemoryPinMacKey`, Android's
/// `JcaPinMacKey`, and its Argon2 a fast fake.
@Suite(.timeLimit(.minutes(1)))
struct SetupPinUseCaseTests {
  private let onboardingRepository = FakeOnboardingRepository()
  private let fixture = KeyVaultFixture()

  private func setupPin(_ pin: String, protector: (any PinProtector)? = nil) async throws
    -> SetupPinUseCase.Result
  {
    try await SetupPinUseCase(
      onboardingRepository: onboardingRepository, pinProtector: protector ?? fixture.vault)(
        .init(pin: pin))
  }

  /// The records handed to `setPin`, in order.
  private var storedRecords: [String] {
    onboardingRepository.calls.compactMap {
      if case .setPin(let record) = $0 { return record }
      return nil
    }
  }

  @Test("successful PIN setup returns Success")
  func success() async throws {
    let result = try await setupPin("123456")

    #expect(result == .success)
    // Setup stores the vault's marker, and the vault opens for this PIN only
    #expect(storedRecords == [KeyVault.recordMarker])
    #expect(fixture.keyGate.isOpen)
    fixture.keyGate.close()
    #expect(try await fixture.vault.unlockWithPin("654321") == .mismatch)
    #expect(try await fixture.vault.unlockWithPin("123456") == .opened)
  }

  @Test("stored record is the vault's marker, never a hash of the PIN")
  func markerOnly() async throws {
    let pins = ["000000", "123456", "999999", "482915", "010101"]
    for pin in pins { _ = try await setupPin(pin) }

    #expect(storedRecords == [String](repeating: "v3:vault", count: pins.count))
    #expect(!storedRecords.contains(Self.sha256Of123456))
  }

  @Test(
    "a PIN that is not exactly six digits returns Error",
    arguments: [
      "", "12345", "1234567", "12345a", "      ", "12\n456", "\u{1F600}\u{1F600}\u{1F600}",
    ])
  func notSixDigits(pin: String) async throws {
    #expect(try await setupPin(pin) == .error(message: "PIN must be 6 digits"))
    #expect(storedRecords.isEmpty)
  }

  @Test("the parameters' text carries no PIN")
  func paramsText() {
    let params = SetupPinUseCase.Params(pin: "secret-pin-9")

    #expect(!"\(params)".contains("secret-pin-9"))
    #expect(!String(reflecting: params).contains("secret-pin-9"))
  }

  @Test("repository error returns Error with message")
  func repositoryError() async throws {
    onboardingRepository.stub { $0.setPin = { _ in throw TestFailure("Repository error") } }

    let result = try await setupPin("123456")

    #expect(result == .error(message: "Repository error"))
  }

  @Test("should return Error and store nothing when the PIN key cannot be used")
  func pinKeyFails() async throws {
    fixture.macKey.keychainFails = true

    let result = try await setupPin("123456")

    // The Keychain's own message stays off the screen
    #expect(result == .error(message: "Failed to setup PIN"))
    #expect(storedRecords.isEmpty)
  }

  @Test("should rethrow cancellation from setPin")
  func rethrowsCancellation() async {
    // Given - the caller's task is cancelled while the PIN record is being stored
    onboardingRepository.stub { $0.setPin = { _ in throw CancellationError() } }

    // When / Then - the cancellation propagates instead of surfacing as a PIN setup error
    await #expect(throws: CancellationError.self) { try await setupPin("123456") }
    #expect(storedRecords.count == 1)
  }

  @Test("PIN is protected before storage")
  func protectedBeforeStorage() async throws {
    let pin = "999999"

    _ = try await setupPin(pin)

    // The plain PIN stays out of storage, and out of the vault file
    let record = try #require(storedRecords.first)
    #expect(storedRecords.count == 1)
    #expect(record != pin)
    #expect(!record.contains(pin))
    #expect(!(try fixture.bytes().contains(Array(pin.utf8))))
  }

  @Test("different PINs produce vaults that open for their own PIN only")
  func differentVaults() async throws {
    _ = try await setupPin("111111")
    let first = try fixture.bytes()
    fixture.keyGate.close()
    try FileManager.default.removeItem(at: fixture.vaultFile)
    _ = try await setupPin("222222")
    let second = try fixture.bytes()
    fixture.keyGate.close()

    #expect(first != second)
    #expect(try await fixture.vault.unlockWithPin("222222") == .opened)
    #expect(try await fixture.vault.unlockWithPin("111111") == .mismatch)
  }

  // MARK: Not on Android

  @Test("should rethrow a cancellation of the PIN key and store nothing")
  func rethrowsProtectCancellation() async {
    let protector = FakePinProtector()
    protector.stub { $0.protect = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) {
      _ = try await setupPin("123456", protector: protector)
    }
    #expect(storedRecords.isEmpty)
  }

  @Test("should return Error and store nothing over a vault that finished setup")
  func committedVaultRefused() async throws {
    _ = try await setupPin("123456")
    try await fixture.vault.commit()
    fixture.keyGate.close()
    let before = try fixture.bytes()
    let recordsBefore = storedRecords.count

    let result = try await setupPin("654321")

    #expect(result == .error(message: "Failed to setup PIN"))
    #expect(storedRecords.count == recordsBefore)
    #expect(try fixture.bytes() == before)
  }

  /// SHA-256("123456") as lowercase hex, computed independently of the app code.
  private static let sha256Of123456 =
    "8d969eef6ecad3c29a3a629280e686cf0c3f5d5a86aff3ca12020c923adc6c92"
}
