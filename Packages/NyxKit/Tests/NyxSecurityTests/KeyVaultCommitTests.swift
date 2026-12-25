import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxSecurity

/// A vault that finished setup is never replaced, the biometric flag survives a PIN setup that
/// reuses the keys, and every write syncs its directory after the rename. Ported from nyx-android's
/// `KeyVaultCommitTest`.
///
/// Not ported, as there is no biometric cipher over the vault file:
/// - `any bad padding from the biometric cipher is a mismatch, not an unverifiable vault`
///
/// `create with the keys loaded keeps the biometric block of the vault they came from` becomes
/// `create with the keys loaded keeps the biometric flag of the vault they came from`: the block
/// is the Keychain item, which the flag stands for.
@Suite(.timeLimit(.minutes(1)))
struct KeyVaultCommitTests {
  private let fixture = KeyVaultFixture()
  private static let pin = KeyVaultFixture.pin
  private static let newPin = "246810"

  private var vault: KeyVault { fixture.vault }

  private func header() throws -> VaultHeader {
    try fixture.decoded().header
  }

  @Test("a new vault is not committed, and commit marks it without the PIN and keeps the flag")
  func commitMarksTheVault() async throws {
    // Given
    try await vault.create(pin: Self.pin)
    try await vault.setBiometricFlag(true)
    #expect(try !header().isCommitted)
    #expect(try await !vault.hasCommittedVault())

    // When
    try await vault.commit()
    try await vault.commit()

    // Then
    #expect(try header().isCommitted)
    #expect(try header().hasBiometricBlock)
    #expect(try await vault.hasCommittedVault())
    fixture.keyGate.close()
    #expect(try await vault.unlockWithPin(Self.pin) == .opened)
  }

  @Test("create is refused over a committed vault, which stays as it was")
  func createRefusedOverCommitted() async throws {
    // Given - a finished install
    try await vault.create(pin: Self.pin)
    let keys = try fixture.gateKeys()
    try await vault.commit()
    fixture.keyGate.close()
    let before = try fixture.bytes()
    try fixture.touch(fixture.databaseFile)

    // When / Then - another PIN setup, with no keys loaded, as after a lost setup flag
    await #expect(throws: PinProtectorError.committedVault) {
      try await vault.create(pin: Self.newPin)
    }
    #expect(try fixture.bytes() == before)
    #expect(
      FileManager.default.fileExists(atPath: fixture.databaseFile.path),
      "the database was not deleted")
    #expect(fixture.keyGate.isCleared)
    #expect(try await vault.unlockWithPin(Self.pin) == .opened)
    #expect(try fixture.gateKeys() == keys)
  }

  @Test("create fails over a vault that cannot be read, and deletes nothing")
  func createFailsOverUnreadable() async throws {
    try await vault.create(pin: Self.pin)
    let before = try fixture.bytes()
    fixture.keyGate.close()
    try fixture.touch(fixture.databaseFile)
    let path = fixture.vaultFile.path(percentEncoded: false)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)

    await #expect(throws: (any Error).self) { try await vault.create(pin: Self.newPin) }

    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
    #expect(try fixture.bytes() == before)
    #expect(FileManager.default.fileExists(atPath: fixture.databaseFile.path))
    #expect(try await vault.unlockWithPin(Self.pin) == .opened)
  }

  @Test("protect is refused over a committed vault too")
  func protectRefusedOverCommitted() async throws {
    try await vault.create(pin: Self.pin)
    try await vault.commit()
    fixture.keyGate.close()

    await #expect(throws: PinProtectorError.committedVault) {
      _ = try await vault.protect(pin: Self.newPin)
    }
  }

  @Test("create over an uncommitted vault still replaces it, as a second try at the PIN step does")
  func createReplacesUncommitted() async throws {
    try await vault.create(pin: Self.pin)
    fixture.keyGate.close()

    try await vault.create(pin: Self.newPin)
    fixture.keyGate.close()

    #expect(try await vault.unlockWithPin(Self.pin) == .mismatch)
    #expect(try await vault.unlockWithPin(Self.newPin) == .opened)
  }

  @Test("a PIN change leaves the vault committed")
  func rewrapKeepsCommitted() async throws {
    try await vault.create(pin: Self.pin)
    try await vault.commit()

    _ = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)

    #expect(try header().isCommitted)
  }

  @Test("with no vault nothing is committed and commit does nothing")
  func noVault() async throws {
    try await vault.commit()

    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path))
    #expect(try await !vault.hasCommittedVault())
  }

  @Test("create with the keys loaded keeps the biometric flag of the vault they came from")
  func createKeepsTheFlag() async throws {
    // Given - the user went back to the PIN step after turning biometrics on
    try await vault.create(pin: Self.pin)
    let keys = try fixture.gateKeys()
    try await vault.setBiometricFlag(true)

    // When
    try await vault.create(pin: Self.newPin)

    // Then - same keys, flag kept, and the new PIN opens them
    #expect(try header().hasBiometricBlock)
    fixture.keyGate.close()
    #expect(try await vault.unlockWithPin(Self.newPin) == .opened)
    #expect(try fixture.gateKeys() == keys)
  }

  @Test("create without the keys loaded drops the biometric flag of a vault it replaces")
  func createWithoutKeysDropsTheFlag() async throws {
    try await vault.create(pin: Self.pin)
    try await vault.setBiometricFlag(true)
    fixture.keyGate.close()

    try await vault.create(pin: Self.newPin)

    #expect(try !header().hasBiometricBlock)
  }

  @Test("every write syncs the directory once the rename is done")
  func writesSyncTheDirectory() async throws {
    try await vault.create(pin: Self.pin)
    #expect(
      fixture.directorySyncs == [
        KeyVaultFixture.DirectorySync(directory: fixture.directory, renamed: true)
      ])

    try await vault.commit()
    _ = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)
    try await vault.setBiometricFlag(true)

    #expect(fixture.directorySyncs.count == 4)
    #expect(fixture.directorySyncs.allSatisfy { $0.directory == fixture.directory && $0.renamed })
  }

  @Test("a commit that does not change the vault writes nothing")
  func repeatedCommitWritesNothing() async throws {
    try await vault.create(pin: Self.pin)
    try await vault.commit()
    let syncs = fixture.directorySyncs.count

    try await vault.commit()

    #expect(fixture.directorySyncs.count == syncs)
  }

  @Test("a vault of another format is neither committed nor absent, and is replaced by a create")
  func foreignVault() async throws {
    try fixture.touch(fixture.vaultFile)

    try await vault.commit()
    await #expect(throws: VaultFormatError.wrongLength) { try await vault.hasCommittedVault() }
    #expect(await vault.hasVault())

    try await vault.create(pin: Self.pin)
    #expect(try fixture.bytes().count == 245)
    #expect(try await !vault.hasCommittedVault())
  }
}
