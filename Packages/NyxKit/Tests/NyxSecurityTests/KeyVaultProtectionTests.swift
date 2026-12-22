import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxSecurity

/// How the vault file sits on the disk, which Android's `KeyVault` leaves to the app's private
/// directory and `allowBackup="false"`: the directory and the file are readable only while the
/// device is unlocked once the user has unlocked it after boot, no backup carries them, a write that
/// fails leaves no temporary file, and the directory is synced once the rename is done.
///
/// The file protection is read back from the requests the vault made to a `RecordingFileManager`,
/// as a simulator's file system keeps no protection class; the backup exclusion is read from the
/// file system itself.
@Suite(.timeLimit(.minutes(1)))
struct KeyVaultProtectionTests {
  private let files = RecordingFileManager()
  private let fixture: KeyVaultFixture

  init() {
    fixture = KeyVaultFixture(files: files)
  }

  @Test("the vault's directory and its temporary file are made with complete file protection")
  func completeProtection() async throws {
    // When
    try await fixture.vault.create(pin: KeyVaultFixture.pin)

    // Then - the directory is made and set with it, and so is the file the bytes go in
    let requests = files.requests.filter { $0.path.hasPrefix(fixture.directory.path) }
    let directory = fixture.directory.path(percentEncoded: false)
    #expect(
      requests.filter { $0.path == directory || $0.path + "/" == directory }.map(\.protection)
        == [.complete, .complete])
    #expect(
      requests.filter { $0.path == fixture.tempFile.path(percentEncoded: false) }.map(\.protection)
        == [.complete])
    #expect(KeyVault.fileProtection == .complete)
  }

  @Test("a change of the biometric flag or the PIN writes with the same protection")
  func everyWriteIsProtected() async throws {
    try await fixture.vault.create(pin: KeyVaultFixture.pin)
    try await fixture.vault.setBiometricFlag(true)
    #expect(
      try await fixture.vault.rewrapPin(currentPin: KeyVaultFixture.pin, newPin: "246810")
        == .done(duressCleared: false))
    try await fixture.vault.commit()

    let temp = fixture.tempFile.path(percentEncoded: false)
    let writes = files.requests.filter { $0.path == temp }
    #expect(writes.count == 4)
    #expect(writes.allSatisfy { $0.protection == .complete })
  }

  @Test("the directory and the file are excluded from backups")
  func excludedFromBackup() async throws {
    try await fixture.vault.create(pin: KeyVaultFixture.pin)

    for url in [fixture.directory, fixture.vaultFile] {
      let fresh = URL(filePath: url.path(percentEncoded: false))
      let excluded = try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey])
      #expect(excluded.isExcludedFromBackup == true, "\(url.lastPathComponent)")
    }
  }

  @Test("a write that cannot be renamed into place throws and leaves no temporary file")
  func failedRenameLeavesNoTempFile() async throws {
    // Given - a directory with a file in it where the vault goes, which no rename replaces
    try fixture.touch(fixture.vaultFile.appending(path: "occupied"))

    // When / Then
    await #expect(throws: VaultError.self) {
      try await fixture.vault.create(pin: KeyVaultFixture.pin)
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.tempFile.path(percentEncoded: false)))
    #expect(!fixture.keyGate.isOpen)
    #expect(fixture.directorySyncs.isEmpty, "no sync for a rename that did not happen")
  }

  @Test("the directory is synced once for a write, after the vault is in place")
  func directorySyncedAfterTheRename() async throws {
    try await fixture.vault.create(pin: KeyVaultFixture.pin)

    #expect(fixture.directorySyncs.count == 1)
    #expect(fixture.directorySyncs.first?.renamed == true)
    #expect(fixture.directorySyncs.first?.directory == fixture.directory)
  }
}
