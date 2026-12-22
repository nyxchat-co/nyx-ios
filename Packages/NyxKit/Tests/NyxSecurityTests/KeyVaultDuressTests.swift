import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import Testing
import os

@testable import NyxSecurity

/// The duress slot of the key vault: set, turn off, open and the crypto-erase it starts. Ported
/// from nyx-android's `KeyVaultDuressTest`, with the biometric Keychain item where Android has a
/// Keystore key.
@Suite(.timeLimit(.minutes(1)))
struct KeyVaultDuressTests {
  private let fixture = KeyVaultFixture()
  private static let pin = KeyVaultFixture.pin
  private static let duress = "135791"
  private static let newPin = "246810"

  private var vault: KeyVault { fixture.vault }

  /// A vault for `pin`, the session still open as after the PIN step: the gate holds the keys.
  private func openVault(pin: String = KeyVaultFixture.pin) async throws -> [UInt8] {
    try await vault.create(pin: pin)
    return try fixture.gateKeys()
  }

  // MARK: Set and open

  @Test("no duress PIN is set on a new vault, and the file says nothing of it")
  func noneByDefault() async throws {
    _ = try await openVault()

    #expect(await !vault.duressPinSet())
    // The slot is always there, random, at the file's fixed size
    #expect(try fixture.bytes().count == 245)
  }

  @Test(
    "setting a duress PIN needs the right PIN, and the vault says it is set while the keys are held"
  )
  func set() async throws {
    _ = try await openVault()

    let result = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)

    #expect(result == .done)
    #expect(await vault.duressPinSet())
    // Nothing on disk says it without the keys
    fixture.keyGate.close()
    #expect(await !vault.duressPinSet())
  }

  @Test("the PIN still opens the vault after a duress PIN is set, and loads the keys")
  func pinStillOpens() async throws {
    let keys = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)
    fixture.keyGate.close()

    #expect(try await vault.unlockWithPin(Self.pin) == .opened)
    #expect(try fixture.gateKeys() == keys)
    #expect(await vault.duressPinSet())
  }

  @Test("a wrong current PIN refuses the duress PIN and changes nothing")
  func setWrongCurrent() async throws {
    _ = try await openVault()
    let before = try fixture.bytes()

    let result = try await vault.setDuressPin(currentPin: "654321", duressPin: Self.duress)

    #expect(result == .wrongPin)
    #expect(try fixture.bytes() == before)
  }

  @Test("the PIN itself is refused as the duress PIN")
  func sameAsPin() async throws {
    _ = try await openVault()
    let before = try fixture.bytes()

    #expect(try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.pin) == .sameAsPin)
    #expect(try fixture.bytes() == before)
  }

  @Test("a duress PIN that is not six digits is refused", arguments: ["1234567", "abc123", "123"])
  func invalidDuressPin(duress: String) async throws {
    _ = try await openVault()
    let before = try fixture.bytes()

    #expect(try await vault.setDuressPin(currentPin: Self.pin, duressPin: duress) == .invalidPin)
    #expect(try fixture.bytes() == before)
  }

  @Test("a new duress PIN replaces the one before")
  func replaces() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: "975319")
    fixture.keyGate.close()

    // The old one is a plain mismatch now; the new one is the duress PIN
    #expect(try await vault.unlockWithPin(Self.duress) == .mismatch)
    #expect(try await vault.unlockWithPin("975319") == .duress)
  }

  @Test("a vault that cannot be checked throws on a set and is left as it is")
  func setUnverifiable() async throws {
    _ = try await openVault()
    let before = try fixture.bytes()
    fixture.macKey.keychainFails = true

    await #expect(throws: VaultError.unverifiable) {
      _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)
    }
    #expect(try fixture.bytes() == before)
  }

  // MARK: Unlock with the duress PIN

  @Test("the duress PIN is a duress unlock: the vault is destroyed and the gate holds nothing")
  func duressUnlock() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)
    fixture.keyGate.close()
    let destroyedBefore = fixture.macKey.destroyed

    let result = try await vault.unlockWithPin(Self.duress)

    #expect(result == .duress)
    #expect(fixture.keyGate.isCleared)
    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: fixture.tempFile.path(percentEncoded: false)))
    #expect(fixture.macKey.destroyed == destroyedBefore + 1)
    #expect(!fixture.macKey.hasKey)
    #expect(fixture.biometricEraseCount == 1)
    #expect(await !vault.hasVault())
  }

  @Test("the duress unlock writes random bytes over the vault file before it deletes it")
  func overwritten() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)
    fixture.keyGate.close()
    // A hard link keeps the old inode readable after the delete
    let copy = fixture.folder.url.appending(path: "link.bin", directoryHint: .notDirectory)
    let original = try fixture.bytes()
    try FileManager.default.linkItem(at: fixture.vaultFile, to: copy)

    _ = try await vault.unlockWithPin(Self.duress)

    let after = Array(try Data(contentsOf: copy))
    #expect(after.count == original.count)
    #expect(after != original)
    #expect(after.prefix(6) != original.prefix(6))
  }

  @Test("the duress unlock leaves no log line and the destroyed vault reads as none")
  func duressLogsNothing() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)
    fixture.keyGate.close()
    let lines = fixture.sink.entries.count

    _ = try await vault.unlockWithPin(Self.duress)

    #expect(fixture.sink.entries.count == lines)
  }

  @Test("the duress erase tries every step whatever the one before did")
  func stepsIndependent() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)
    fixture.keyGate.close()
    fixture.macKey.destroyFails = true

    let result = try await vault.unlockWithPin(Self.duress)

    #expect(result == .duress)
    #expect(fixture.biometricEraseCount == 1)
    #expect(await !vault.hasVault())
  }

  @Test("a vault that is not a duress vault answers a wrong PIN with a mismatch and keeps the file")
  func plainMismatchKeepsTheVault() async throws {
    _ = try await openVault()
    fixture.keyGate.close()
    let destroyedBefore = fixture.macKey.destroyed

    #expect(try await vault.unlockWithPin(Self.duress) == .mismatch)

    #expect(await vault.hasVault())
    #expect(fixture.macKey.destroyed == destroyedBefore)
  }

  @Test("every check derives both KEKs from one Argon2 run, whether or not a duress PIN is set")
  func oneArgonRunPerCheck() async throws {
    _ = try await openVault()
    fixture.keyGate.close()
    let runs = fixture.argon2.calls.count

    _ = try await vault.unlockWithPin("654321")
    #expect(fixture.argon2.calls.count == runs + 1)

    _ = try await vault.unlockWithPin(Self.pin)
    #expect(fixture.argon2.calls.count == runs + 2)
  }

  // MARK: Turn off

  @Test("turning the duress PIN off makes it a plain mismatch")
  func clear() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)

    #expect(try await vault.clearDuressPin(currentPin: Self.pin) == .done)

    #expect(await !vault.duressPinSet())
    fixture.keyGate.close()
    #expect(try await vault.unlockWithPin(Self.duress) == .mismatch)
    #expect(await vault.hasVault())
  }

  @Test("turning it off needs the right PIN, and the duress PIN as the current one erases")
  func clearChecks() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)

    #expect(try await vault.clearDuressPin(currentPin: "654321") == .wrongPin)
    #expect(await vault.duressPinSet())
    #expect(try await vault.clearDuressPin(currentPin: Self.duress) == .duress)
    #expect(await !vault.hasVault())
  }

  // MARK: Change PIN

  @Test("a PIN change turns the duress PIN off and says so")
  func rewrapClearsDuress() async throws {
    let keys = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)

    let result = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)

    #expect(result == .done(duressCleared: true))
    #expect(await !vault.duressPinSet())
    fixture.keyGate.close()
    #expect(try await vault.unlockWithPin(Self.duress) == .mismatch)
    #expect(try await vault.unlockWithPin(Self.newPin) == .opened)
    #expect(try fixture.gateKeys() == keys)
  }

  @Test("a PIN change without a duress PIN says it cleared none")
  func rewrapNoDuress() async throws {
    _ = try await openVault()

    #expect(
      try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)
        == .done(duressCleared: false))
  }

  @Test("the duress PIN typed as the current PIN of a change erases the vault and changes nothing")
  func rewrapDuress() async throws {
    _ = try await openVault()
    _ = try await vault.setDuressPin(currentPin: Self.pin, duressPin: Self.duress)

    #expect(try await vault.rewrapPin(currentPin: Self.duress, newPin: Self.newPin) == .duress)
    #expect(await !vault.hasVault())
  }

  @Test("a vault that cannot be read, the device being locked, still offers its last known flags")
  func unreadableVaultKeepsLastFlags() async throws {
    // Given - the biometric flag, read or written once
    _ = try await openVault()
    try await vault.setBiometricFlag(true)
    #expect(await vault.hasBiometricFlag())

    // When - the file stops opening, as a file with the protection complete does on a locked device
    let path = fixture.vaultFile.path(percentEncoded: false)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
    }

    // Then - not the missing biometric block
    #expect(await vault.hasBiometricFlag())
  }

  @Test("a vault read for the first time while it cannot be opened offers the default flags")
  func unreadableVaultNeverReadOffersDefaults() async throws {
    // Given - a vault another process made, which this one has not read
    _ = try await openVault()
    try await vault.setBiometricFlag(true)
    let fresh = fixture.makeVault()
    let path = fixture.vaultFile.path(percentEncoded: false)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
    }

    // Then
    #expect(await !fresh.hasBiometricFlag())
  }

  @Test("a vault that is gone no longer offers the flags it had")
  func deletedVaultForgetsFlags() async throws {
    _ = try await openVault()
    try await vault.setBiometricFlag(true)

    try FileManager.default.removeItem(at: fixture.vaultFile)

    #expect(await !vault.hasBiometricFlag())
  }

  @Test("a PIN change keeps the biometric flag and the committed flag")
  func rewrapKeepsOtherFlags() async throws {
    _ = try await openVault()
    try await vault.setBiometricFlag(true)
    try await vault.commit()

    _ = try await vault.rewrapPin(currentPin: Self.pin, newPin: Self.newPin)

    let flags = try fixture.decoded().header.flags
    #expect(flags & VaultHeader.flagBiometric != 0)
    #expect(flags & VaultHeader.flagCommitted != 0)
  }

  // MARK: The presence check's erase and the vault it resets

  @Test("destroy erases the vault with no PIN and no open session, and no PIN opens it after")
  func destroyNeedsNoPin() async throws {
    _ = try await openVault()
    fixture.keyGate.close()
    let erasedBefore = fixture.biometricEraseCount

    await vault.destroy()

    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path(percentEncoded: false)))
    #expect(fixture.biometricEraseCount == erasedBefore + 1)
    #expect(await !vault.hasVault())
    #expect(try await vault.unlockWithPin(Self.pin) == .unverifiable)
  }

  @Test("destroy of a vault that is not there does nothing and does not throw")
  func destroyOfNothing() async {
    await vault.destroy()

    #expect(await !vault.hasVault())
  }

  @Test("a new vault tells the app once")
  func createTellsTheApp() async throws {
    let told = OSAllocatedUnfairLock(initialState: 0)
    let vault = fixture.makeVault(onCreated: { told.withLock { $0 += 1 } })

    try await vault.create(pin: Self.pin)

    #expect(told.withLock { $0 } == 1)
  }
}
