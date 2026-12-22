import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxSecurity

/// The key vault over a temporary directory, an in-memory PIN key and a fake Argon2: create,
/// unlock, change PIN and the flags. Ported from nyx-android's `KeyVaultTest`.
///
/// Not ported, as the vault file has no biometric block (the keys of a biometric unlock sit in a
/// Keychain item, `BiometricVaultImplTests`):
/// - `a PIN change leaves the biometric block bytes as they were`
/// - `a cipher under another key does not open the biometric block`
///
/// The other biometric cases are `BiometricVaultImplTests`', under Android's names: `a biometric
/// block opens the same keys with no PIN, and survives a PIN change`, `adding the biometric block
/// needs no PIN and leaves the PIN unlock working`, `a biometric block cannot be added when the
/// gate holds no keys` and `removing the biometric block clears it and deletes its item, and the
/// PIN still opens the vault`.
@Suite(.timeLimit(.minutes(1)))
struct KeyVaultTests {
  private let fixture = KeyVaultFixture()
  private static let pin = KeyVaultFixture.pin
  private static let wrongPin = "654321"
  private static let newPin = "246810"

  private var vault: KeyVault { fixture.vault }

  /// A vault made for `pin` with random keys, then the session closed as a lock does; the keys.
  private func createdVault() async throws -> [UInt8] {
    try await vault.create(pin: Self.pin)
    let keys = try fixture.gateKeys()
    fixture.keyGate.close()
    return keys
  }

  // MARK: Create and unlock

  @Test("create then unlock with the right PIN opens the same 64 bytes")
  func createThenUnlock() async throws {
    // Given
    try await vault.create(pin: Self.pin)
    let created = try fixture.gateKeys()
    #expect(created.count == 64)
    #expect(fixture.keyGate.isOpen, "create opens the gate")
    fixture.keyGate.close()

    // When
    let unlocked = try await vault.unlockWithPin(Self.pin)

    // Then - the keys are loaded, the gate is not opened
    #expect(unlocked == .opened)
    #expect(try fixture.gateKeys() == created)
    #expect(!fixture.keyGate.isOpen)
  }

  @Test("a PIN check in an open session that locks meanwhile does not load the keys again")
  func stepUpDoesNotReloadAfterTheLock() async throws {
    try await vault.create(pin: Self.pin)
    let gate = TestGate()
    fixture.argon2.hold { try await gate.wait() }
    let vault = vault
    let started = fixture.argon2.calls.count
    let check = Task { try await vault.unlockWithPin(Self.pin) }
    #expect(await waitUntil { fixture.argon2.calls.count > started })

    fixture.keyGate.close()
    gate.open()

    #expect(try await check.value == .opened)
    #expect(fixture.keyGate.isCleared)
  }

  @Test("a wrong PIN is a mismatch and loads nothing")
  func wrongPin() async throws {
    _ = try await createdVault()

    let result = try await vault.unlockWithPin(Self.wrongPin)

    #expect(result == .mismatch)
    #expect(fixture.keyGate.isCleared)
  }

  @Test("random keys differ from one vault to the next")
  func randomKeysDiffer() async throws {
    let first = try await createdVault()
    try FileManager.default.removeItem(at: fixture.vaultFile)
    let second = try await createdVault()

    #expect(first != second)
  }

  @Test("a vault made where no file exists gets a new KEK key, one left behind is dropped")
  func newVaultNewKey() async throws {
    _ = try await createdVault()
    let generated = fixture.macKey.keysGenerated
    let destroyed = fixture.macKey.destroyed
    try FileManager.default.removeItem(at: fixture.vaultFile)

    _ = try await createdVault()

    #expect(fixture.macKey.destroyed == destroyed + 1)
    #expect(fixture.macKey.keysGenerated == generated + 1)
  }

  @Test("a truncated file is unverifiable, never a mismatch")
  func truncatedFile() async throws {
    _ = try await createdVault()
    try fixture.replace(Array(try fixture.bytes().prefix(100)))

    #expect(try await vault.unlockWithPin(Self.pin) == .unverifiable)
  }

  @Test("no file is unverifiable")
  func noFile() async throws {
    #expect(await !vault.hasVault())

    #expect(try await vault.unlockWithPin(Self.pin) == .unverifiable)
  }

  @Test("a lost KEK key is unverifiable and no key is generated")
  func lostKekKey() async throws {
    _ = try await createdVault()
    let generated = fixture.macKey.keysGenerated
    fixture.macKey.loseKey()

    #expect(try await vault.unlockWithPin(Self.pin) == .unverifiable)
    #expect(fixture.macKey.keysGenerated == generated)
  }

  @Test("a failing Keychain is unverifiable")
  func failingKeychain() async throws {
    _ = try await createdVault()
    fixture.macKey.keychainFails = true

    #expect(try await vault.unlockWithPin(Self.pin) == .unverifiable)
  }

  @Test("a failing Argon2 is unverifiable")
  func failingArgon2() async throws {
    _ = try await createdVault()
    fixture.argon2.fail(with: TestFailure("native library"))

    #expect(try await vault.unlockWithPin(Self.pin) == .unverifiable)
  }

  @Test("a copied vault is useless on a device with another KEK key")
  func copiedVault() async throws {
    // Given - a vault made on one device and unlocked on another, which has its own PIN key
    _ = try await createdVault()
    let otherDevice = InMemoryPinMacKey()
    _ = try otherDevice.macCreatingKey(SecretBytes(copying: [1]))
    let vault = fixture.makeVault(macKey: otherDevice, keyGate: KeyGate())

    // When
    let result = try await vault.unlockWithPin(Self.pin)

    // Then - the right PIN does not open it
    #expect(result == .mismatch)
  }

  @Test("the vault file is written whole, with no temp file left")
  func writtenWhole() async throws {
    _ = try await createdVault()

    #expect(try fixture.bytes().count == 245)
    #expect(fixture.folder.files(under: fixture.directory) == [KeyVault.fileName])
  }

  @Test("every secret buffer made on the way is wiped")
  func buffersWiped() async throws {
    // When
    try await vault.create(pin: Self.pin)
    fixture.keyGate.close()
    _ = try await vault.unlockWithPin(Self.pin)

    // Then - the PIN bytes, Argon2's outputs and the MAC inputs
    #expect(!fixture.argon2.secrets.isEmpty)
    #expect(fixture.argon2.secrets.allSatisfy(isWiped))
    #expect(fixture.argon2.outputs.allSatisfy(isWiped))
    #expect(fixture.macKey.inputs.allSatisfy(isWiped))
  }

  @Test("an unverifiable vault logs the type of what failed and never the PIN")
  func logsTypesOnly() async throws {
    _ = try await createdVault()
    fixture.argon2.fail(with: TestFailure("secret \(Self.pin)"))

    _ = try await vault.unlockWithPin(Self.pin)

    let security = fixture.sink.entries.filter { $0.category.hasPrefix("SECURITY_") }.map(\.message)
    #expect(security.contains("Vault KEK could not be derived: TestFailure"))
    #expect(!fixture.sink.messages.contains { $0.contains(Self.pin) })
  }

  // MARK: Create's two cases

  @Test("create with keys already loaded wraps those same keys")
  func createWithLoadedKeys() async throws {
    // Given - the user set a PIN, went back and set another
    try await vault.create(pin: Self.pin)
    let first = try fixture.gateKeys()

    // When
    try await vault.create(pin: Self.newPin)

    // Then
    #expect(try fixture.gateKeys() == first)
    fixture.keyGate.close()
    #expect(try await vault.unlockWithPin(Self.pin) == .mismatch)
    #expect(try await vault.unlockWithPin(Self.newPin) == .opened)
    #expect(try fixture.gateKeys() == first)
  }

  @Test("create without loaded keys deletes the stores no vault can open")
  func createDeletesStrayStores() async throws {
    // Given - an onboarding that stopped before it was committed, and a process death after
    try fixture.touch(fixture.databaseFile)
    try fixture.touch(fixture.naviaFile)

    // When
    try await vault.create(pin: Self.pin)

    // Then
    #expect(!FileManager.default.fileExists(atPath: fixture.databaseFile.path))
    #expect(!FileManager.default.fileExists(atPath: fixture.naviaFile.path))
  }

  @Test("create with keys loaded leaves the stores they open")
  func createKeepsStoresOfLoadedKeys() async throws {
    // Given
    fixture.keyGate.load(.testKeys())
    try fixture.touch(fixture.databaseFile)
    try fixture.touch(fixture.naviaFile)

    // When
    try await vault.create(pin: Self.pin)

    // Then
    #expect(FileManager.default.fileExists(atPath: fixture.databaseFile.path))
    #expect(FileManager.default.fileExists(atPath: fixture.naviaFile.path))
    #expect(fixture.keyGate.isOpen)
  }

  @Test("protect makes the vault, opens the gate and returns the marker")
  func protectMakesTheVault() async throws {
    let record = try await vault.protect(pin: Self.pin)

    #expect(record == "v3:vault")
    #expect(fixture.keyGate.isOpen)
    #expect(FileManager.default.fileExists(atPath: fixture.vaultFile.path))
  }

  // MARK: Change PIN

  @Test("rewrapPin makes the old PIN a mismatch and the new one open the same keys")
  func rewrap() async throws {
    // Given
    let keys = try await createdVault()
    _ = try await vault.unlockWithPin(Self.pin)

    // When
    let changed = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)

    // Then
    #expect(changed == .done(duressCleared: false))
    fixture.keyGate.close()
    #expect(try await vault.unlockWithPin(Self.pin) == .mismatch)
    #expect(try await vault.unlockWithPin(Self.newPin) == .opened)
    #expect(try fixture.gateKeys() == keys)
  }

  @Test("rewrapPin with a wrong current PIN changes nothing")
  func rewrapWrongPin() async throws {
    _ = try await createdVault()
    let before = try fixture.bytes()

    #expect(try await vault.rewrapPin(currentPin: Self.wrongPin, newPin: Self.newPin) == .wrongPin)

    #expect(try fixture.bytes() == before)
  }

  @Test("rewrapPin throws when the vault cannot be checked and leaves it as it is")
  func rewrapUnverifiable() async throws {
    _ = try await createdVault()
    let before = try fixture.bytes()
    fixture.macKey.keychainFails = true

    await #expect(throws: VaultError.unverifiable) {
      _ = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)
    }

    #expect(try fixture.bytes() == before)
  }

  @Test("rewrapPin draws a fresh salt and nonce")
  func rewrapFreshSaltAndNonce() async throws {
    _ = try await createdVault()
    let before = try fixture.decoded()

    _ = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)
    let after = try fixture.decoded()

    #expect(before.header.pinSalt != after.header.pinSalt)
    #expect(before.pinNonce != after.pinNonce)
  }

  // MARK: Not on Android

  @Test("a flag change leaves the PIN block as it was, and the PIN still opens the vault")
  func flagsLeaveThePinBlock() async throws {
    _ = try await createdVault()
    let before = try fixture.decoded()

    try await vault.setBiometricFlag(true)
    try await vault.commit()
    let after = try fixture.decoded()

    #expect(after.header.flags == VaultHeader.flagBiometric | VaultHeader.flagCommitted)
    #expect(after.pinCiphertext == before.pinCiphertext)
    #expect(after.pinNonce == before.pinNonce)
    #expect(after.header.pinSalt == before.header.pinSalt)
    #expect(try await vault.unlockWithPin(Self.pin) == .opened)
  }

  @Test("a PIN change keeps the biometric flag")
  func rewrapKeepsTheFlag() async throws {
    _ = try await createdVault()
    try await vault.setBiometricFlag(true)
    _ = try await vault.unlockWithPin(Self.pin)

    _ = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)

    #expect(await vault.hasBiometricFlag())
  }

  @Test("the flag cannot be set with no vault, and clearing it does nothing")
  func flagWithNoVault() async throws {
    await #expect(throws: VaultError.noVault) { try await vault.setBiometricFlag(true) }
    try await vault.setBiometricFlag(false)

    #expect(await !vault.hasBiometricFlag())
    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path))
  }

  @Test("a PIN is normalised to NFKC before it is derived")
  func pinNormalised() async throws {
    try await vault.create(pin: "123456")
    fixture.keyGate.close()

    // The circled digits normalise to the plain ones before the derivation
    #expect(try await vault.unlockWithPin("①②③④⑤⑥") == .opened)
    #expect(fixture.argon2.calls.last?.secret == Array("123456".utf8))
  }

  // MARK: Cancellation

  @Test("an unlock cancelled while its key is derived throws, and loads nothing")
  func cancelledUnlock() async throws {
    _ = try await createdVault()
    fixture.argon2.hold { try await awaitCancellation() }
    let vault = vault
    let started = fixture.argon2.calls.count

    let task = Task { try await vault.unlockWithPin(Self.pin) }
    #expect(await waitUntil { fixture.argon2.calls.count > started })
    task.cancel()

    await #expect(throws: CancellationError.self) { _ = try await task.value }
    #expect(fixture.keyGate.isCleared)
  }

  @Test("an unlock cancelled while it waits for another vault operation throws")
  func cancelledWhileWaiting() async throws {
    _ = try await createdVault()
    let gate = TestGate()
    fixture.argon2.hold { try await gate.wait() }
    let vault = vault
    let first = Task { try await vault.unlockWithPin(Self.pin) }
    #expect(await waitUntil { fixture.argon2.calls.count == 2 })
    let second = Task { try await vault.unlockWithPin(Self.pin) }
    await Task.yield()

    second.cancel()
    gate.open()

    await #expect(throws: CancellationError.self) { _ = try await second.value }
    #expect(try await first.value == .opened)
  }

  @Test("a PIN change cancelled while the current PIN is checked changes nothing")
  func cancelledRewrap() async throws {
    _ = try await createdVault()
    let before = try fixture.bytes()
    fixture.argon2.hold { try await awaitCancellation() }
    let vault = vault
    let started = fixture.argon2.calls.count

    let task = Task { try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin) }
    #expect(await waitUntil { fixture.argon2.calls.count > started })
    task.cancel()

    await #expect(throws: CancellationError.self) { _ = try await task.value }
    #expect(try fixture.bytes() == before)
  }

  @Test("a create cancelled while its key is derived writes nothing and opens nothing")
  func cancelledCreate() async throws {
    fixture.argon2.hold { try await awaitCancellation() }
    let vault = vault

    let task = Task { try await vault.create(pin: Self.pin) }
    #expect(await waitUntil { !fixture.argon2.calls.isEmpty })
    task.cancel()

    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path))
    #expect(!fixture.keyGate.isOpen)
    #expect(fixture.keyGate.isCleared)
  }
}
