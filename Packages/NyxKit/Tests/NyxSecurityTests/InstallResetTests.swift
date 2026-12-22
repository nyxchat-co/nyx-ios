import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Security
import Testing
import os

@testable import NyxSecurity

/// `InstallReset`: a new install starts with no vault, no database, no Navia store and empty
/// Keychain services, as an install of nyx-android after the app was deleted starts with no keys
/// and no preferences. It has no restart and no clear-data screen, which Android's old-install
/// wipe has (`docs/parity.md`).
@Suite(.timeLimit(.minutes(1)))
struct InstallResetTests {
  private let keys = InMemoryKeychainStore()
  private let biometric = InMemoryKeychainStore()
  private let user = InMemoryKeychainStore()
  private let security = InMemoryKeychainStore()
  private let marker = InMemoryInstallMarker()
  private let folder = TemporaryFolder("InstallResetTests")
  private let setupFlag = SetupFlagAnswer()

  private var stores: [InMemoryKeychainStore] { [keys, biometric, user, security] }

  private var containerStores: FileContainerStores { FileContainerStores(root: folder.url) }

  private var reset: InstallReset {
    let flag = setupFlag
    return InstallReset(
      stores: stores, marker: marker, containerStores: containerStores,
      setupFlag: { try flag.read() })
  }

  private var vaultFile: URL {
    folder.url.appending(path: KeyVault.directoryName).appending(path: KeyVault.fileName)
  }
  private var databaseFile: URL {
    folder.url.appending(path: "db").appending(path: "nyx_encrypted.db")
  }
  private var naviaFile: URL {
    folder.url.appending(path: "navia").appending(path: "navia.db")
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private func touch(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: url)
  }

  // MARK: A new install

  @Test("a new install finds none of the old install's keys, PIN, setup, lockout or stores")
  func newInstallEmptiesEverything() async throws {
    // Given - what an install deleted with the app left behind: the Keychain's items, and no vault
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)

    // When
    let didReset = try reset.resetIfNewInstall()

    // Then
    #expect(didReset)
    #expect(marker.exists())
    for store in stores {
      #expect(store.items.isEmpty)
    }
    #expect(!exists(vaultFile) && !exists(databaseFile) && !exists(naviaFile))
    let preferences = SecurePreferences(keychain: user)
    #expect(try !preferences.isSetupComplete())
    #expect(try preferences.getString("voice_playback_speed") == nil)
    var attempts = preferences.getPinAttemptInfo().makeAsyncIterator()
    #expect(try await attempts.next() == .some(nil))
    #expect(try !SecurityPreferences(keychain: security).hasUserAcknowledgedRisk())
  }

  @Test("the erase of a phone takes the history a restore recorded, and the device epoch")
  func eraseTakesTheRestoredHistory() throws {
    // The keys the restore writes, byte for byte those of `UserRestoredHistory` and
    // `DeviceEpochRepositoryImpl`
    let preferences = SecurePreferences(keychain: user)
    try preferences.saveLong("restored_have_until", 1_700_000_000_000)
    try preferences.saveLong("device_epoch", 1_700_000_000_123)

    try reset.erase()

    let after = SecurePreferences(keychain: user)
    #expect(try after.getLong("restored_have_until", defaultValue: -1) == -1)
    #expect(try after.getLong("device_epoch", defaultValue: -1) == -1)
  }

  @Test("a new install empties the biometric item too")
  func emptiesTheBiometricService() throws {
    biometric.seed(Data([1, 2, 3]), account: KeychainBiometricKeyStore.account)

    try reset.resetIfNewInstall()

    #expect(biometric.items.isEmpty)
  }

  @Test("an install already marked, with its vault, keeps every store and reads no Keychain item")
  func markedInstallKeepsStores() throws {
    try marker.create()
    try storeOldInstall()
    let before = stores.map(\.items)
    let callsBefore = stores.map(\.calls)

    let didReset = try reset.resetIfNewInstall()

    #expect(!didReset)
    #expect(stores.map(\.items) == before)
    #expect(stores.map(\.calls) == callsBefore)
    #expect(exists(vaultFile) && exists(databaseFile) && exists(naviaFile))
  }

  @Test("marks the install once, so a second start keeps what the first one stored")
  func secondStartKeepsStores() throws {
    try storeOldInstall()
    try reset.resetIfNewInstall()
    try SecurePreferences(keychain: user).markSetupComplete()
    try touch(vaultFile)

    #expect(try !reset.resetIfNewInstall())
    #expect(try SecurePreferences(keychain: user).isSetupComplete())
  }

  // MARK: The vault is never wiped

  @Test("a vault in the container is never wiped, with no marker it only gets one")
  func vaultWithoutMarker() throws {
    try storeOldInstall()

    let didReset = try reset.resetIfNewInstall()

    #expect(!didReset)
    #expect(marker.exists())
    #expect(exists(vaultFile) && exists(databaseFile) && exists(naviaFile))
    #expect(stores.allSatisfy { !$0.items.isEmpty })
  }

  @Test("a marker that cannot be written next to a vault throws and wipes nothing")
  func vaultWithoutMarkerWriteFails() throws {
    try storeOldInstall()
    marker.failWrites(true)

    #expect(throws: CocoaError.self) { try reset.resetIfNewInstall() }

    #expect(exists(vaultFile))
    #expect(stores.allSatisfy { !$0.items.isEmpty })
  }

  // MARK: The orphan rule

  @Test("a marker with no vault and the database's store left is an orphan, and the reset runs")
  func orphanStores() throws {
    try marker.create()
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)

    let didReset = try reset.resetIfNewInstall()

    #expect(didReset)
    #expect(marker.exists())
    #expect(!exists(databaseFile) && !exists(naviaFile))
    #expect(stores.allSatisfy { $0.items.isEmpty })
  }

  @Test("a marker with no vault and only Navia's store left is an orphan too")
  func orphanNaviaStore() throws {
    try marker.create()
    try touch(naviaFile)

    #expect(try reset.resetIfNewInstall())
    #expect(!exists(naviaFile))
  }

  @Test("a marker with no vault and the setup flag true is an orphan, with no store files")
  func setupFlagWithoutVault() throws {
    try marker.create()
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)
    try FileManager.default.removeItem(at: databaseFile.deletingLastPathComponent())
    try FileManager.default.removeItem(at: naviaFile.deletingLastPathComponent())
    setupFlag.set(.value(true))

    let didReset = try reset.resetIfNewInstall()

    #expect(didReset)
    #expect(stores.allSatisfy { $0.items.isEmpty })
  }

  @Test("a marker with no vault, no store and no setup flag is a fresh install and is left alone")
  func freshInstallWithMarker() throws {
    try marker.create()
    biometric.seed(Data([1]), account: KeychainBiometricKeyStore.account)

    let didReset = try reset.resetIfNewInstall()

    #expect(!didReset)
    #expect(biometric.items.count == 1)
  }

  @Test("a setup flag that cannot be read decides nothing and wipes nothing")
  func unreadableFlag() throws {
    try marker.create()
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)
    try FileManager.default.removeItem(at: databaseFile.deletingLastPathComponent())
    try FileManager.default.removeItem(at: naviaFile.deletingLastPathComponent())
    setupFlag.set(.failure)

    let didReset = try reset.resetIfNewInstall()

    #expect(!didReset)
    #expect(marker.exists())
    #expect(stores.allSatisfy { !$0.items.isEmpty })
  }

  @Test("an unreadable flag does not stop the stores' files from making an orphan")
  func unreadableFlagWithStores() throws {
    try marker.create()
    try touch(databaseFile)
    setupFlag.set(.failure)

    #expect(try reset.resetIfNewInstall())
  }

  // MARK: Interruption and failure

  @Test("a refused Keychain removal throws and writes no marker, so the next start finishes it")
  func refusedRemovalTriesAgain() throws {
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)
    user.fail(with: errSecInteractionNotAllowed)

    #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) {
      try reset.resetIfNewInstall()
    }
    #expect(!marker.exists())
    #expect(!exists(databaseFile) && !exists(naviaFile), "the files went before the Keychain")

    user.fail(with: nil)
    #expect(try reset.resetIfNewInstall())
    #expect(stores.allSatisfy { $0.items.isEmpty })
    #expect(marker.exists())
  }

  @Test("a marker that cannot be written throws, and the next start empties the stores again")
  func markerWriteFailureTriesAgain() throws {
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)
    marker.failWrites(true)

    #expect(throws: CocoaError.self) { try reset.resetIfNewInstall() }
    #expect(!marker.exists())

    marker.failWrites(false)
    try SecurePreferences(keychain: user).markSetupComplete()
    #expect(try reset.resetIfNewInstall())
    #expect(user.items.isEmpty)
  }

  @Test("a reset that crashed after the vault went finishes on the next start")
  func interruptedAfterTheVault() throws {
    // Given - the crash left the database, Navia's store and every Keychain item, and no vault
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)

    // When - the next start
    let didReset = try reset.resetIfNewInstall()

    // Then
    #expect(didReset)
    #expect(!exists(databaseFile) && !exists(naviaFile))
    #expect(stores.allSatisfy { $0.items.isEmpty })
  }

  @Test("the vault is removed before the other stores, so a start never sees a half reset vault")
  func vaultGoesFirst() {
    #expect(
      FileContainerStores.directoryNames == [KeyVault.directoryName, "db", "navia"])
  }

  @Test("a reset that fails to remove a file throws with the marker unwritten")
  func fileRemovalFails() throws {
    let stores = FailingContainerStores()
    let reset = InstallReset(
      stores: self.stores, marker: marker, containerStores: stores, setupFlag: { false })

    #expect(throws: CocoaError.self) { try reset.resetIfNewInstall() }

    #expect(!marker.exists())
    #expect(self.stores.allSatisfy { $0.calls == 0 })
  }

  // MARK: The erase of a phone whose account moved

  @Test(
    "erase deletes the vault, the database and Navia's store and empties every Keychain service")
  func eraseEmptiesEverything() throws {
    try marker.create()
    try storeOldInstall()

    try reset.erase()

    #expect(!exists(vaultFile) && !exists(databaseFile) && !exists(naviaFile))
    #expect(stores.allSatisfy { $0.items.isEmpty })
  }

  @Test("erase leaves the install marker as it is, so the next start is not a new install")
  func eraseKeepsTheMarker() throws {
    try marker.create()
    try storeOldInstall()

    try reset.erase()

    #expect(marker.exists())
    #expect(try !reset.resetIfNewInstall())
  }

  @Test("erase of an empty container does nothing and does not throw")
  func eraseOfNothing() throws {
    try reset.erase()

    #expect(stores.allSatisfy { $0.items.isEmpty })
    #expect(!marker.exists())
  }

  @Test("an erase that fails to remove a file throws and empties no Keychain service")
  func eraseFileRemovalFails() throws {
    try storeOldInstall()
    let failing = InstallReset(
      stores: stores, marker: marker, containerStores: FailingContainerStores(),
      setupFlag: { false })

    #expect(throws: CocoaError.self) { try failing.erase() }

    #expect(stores.allSatisfy { !$0.items.isEmpty })
  }

  // MARK: What lives outside the module's services

  @Test("a new install also erases what alsoErasing erases, after the Keychain services")
  func newInstallErasesTheExtra() throws {
    try storeOldInstall()
    try FileManager.default.removeItem(at: vaultFile)
    let order = OSAllocatedUnfairLock(initialState: [String]())
    let stores = self.stores
    let reset = InstallReset(
      stores: stores, marker: marker, containerStores: containerStores, setupFlag: { false },
      alsoErasing: {
        order.withLock {
          $0.append(stores.allSatisfy { $0.items.isEmpty } ? "after services" : "before services")
        }
      })

    #expect(try reset.resetIfNewInstall())

    #expect(order.withLock { $0 } == ["after services"])
  }

  @Test("an erase that cannot erase the extra throws with the marker unwritten")
  func extraFails() throws {
    let reset = InstallReset(
      stores: stores, marker: marker, containerStores: containerStores, setupFlag: { false },
      alsoErasing: { throw KeychainError(status: -25_308) })

    #expect(throws: KeychainError.self) { try reset.resetIfNewInstall() }

    #expect(!marker.exists())
  }

  @Test("an install already marked erases nothing, the extra included")
  func markedInstallKeepsTheExtra() throws {
    try marker.create()
    try touch(vaultFile)
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let reset = InstallReset(
      stores: stores, marker: marker, containerStores: containerStores, setupFlag: { false },
      alsoErasing: { calls.withLock { $0 += 1 } })

    #expect(try !reset.resetIfNewInstall())

    #expect(calls.withLock { $0 } == 0)
  }

  @Test("the device wipe's erase runs the extra too")
  func eraseRunsTheExtra() throws {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let reset = InstallReset(
      stores: stores, marker: marker, containerStores: containerStores, setupFlag: { false },
      alsoErasing: { calls.withLock { $0 += 1 } })

    try reset.erase()

    #expect(calls.withLock { $0 } == 1)
  }

  // MARK: The vault after a reset

  @Test("a vault made after a reset is kept by the next start, with its stores")
  func vaultCreationAfterAReset() async throws {
    // Given - an old install's leftovers in the vault's container, and a reset that empties them
    let fixture = KeyVaultFixture()
    try fixture.touch(fixture.databaseFile)
    try fixture.touch(fixture.naviaFile)
    biometric.seed(Data([2]), account: KeychainBiometricKeyStore.account)
    let reset = InstallReset(
      stores: stores, marker: marker,
      containerStores: FileContainerStores(root: fixture.folder.url), setupFlag: { false })
    #expect(try reset.resetIfNewInstall())

    // When - setup makes the vault, and the app starts again
    try await fixture.vault.create(pin: KeyVaultFixture.pin)
    try fixture.touch(fixture.databaseFile)
    biometric.seed(Data([3]), account: KeychainBiometricKeyStore.account)

    // Then - a container that holds a vault is wiped of nothing
    #expect(try !reset.resetIfNewInstall())
    #expect(FileManager.default.fileExists(atPath: fixture.vaultFile.path))
    #expect(FileManager.default.fileExists(atPath: fixture.databaseFile.path))
    #expect(biometric.items.count == 1)
  }

  // MARK: The defaults

  @Test(
    "empties the five services of this module in the access group, the resume ticket's among them")
  func defaultStores() throws {
    let group = "ABCDE12345.com.nyx.nyxchat"
    let reset = InstallReset(accessGroup: group, alsoErasing: {})

    let stores = reset.stores.compactMap { $0 as? KeychainStore }
    #expect(stores.count == reset.stores.count)
    #expect(stores.map(\.service) == InstallReset.services)
    #expect(stores.allSatisfy { $0.accessGroup == group })
    #expect(
      InstallReset.services == [
        SecureEnclavePinKey.keychainService, KeychainBiometricKeyStore.service,
        SecurePreferences.keychainService, SecurityPreferences.keychainService,
        KeychainSessionTicket.service,
      ])
    #expect(
      InstallReset.services == [
        "com.nyx.nyxchat.keys", "com.nyx.nyxchat.biometric", "com.nyx.nyxchat.user_prefs",
        "com.nyx.nyxchat.security_prefs", "com.nyx.nyxchat.resume",
      ])
    let file = try #require(reset.marker as? FileInstallMarker)
    #expect(
      file.url
        == URL.applicationSupportDirectory.appending(path: InstallReset.markerFileName))
    let container = try #require(reset.containerStores as? FileContainerStores)
    #expect(container.root == URL.applicationSupportDirectory)
  }

  @Test("the marker file is written with its directory, read back and removed")
  func fileMarker() throws {
    let marker = FileInstallMarker(
      url: folder.url.appending(path: "Application Support")
        .appending(path: InstallReset.markerFileName))

    #expect(!marker.exists())
    try marker.create()
    #expect(marker.exists())
    try marker.create()
    #expect(marker.exists())
    try marker.remove()
    #expect(!marker.exists())
    try marker.remove()
  }

  @Test("the container's stores are found and removed by directory")
  func fileContainerStores() throws {
    let stores = containerStores
    #expect(!stores.hasVault() && !stores.hasDatabaseStore())

    try touch(vaultFile)
    #expect(stores.hasVault() && !stores.hasDatabaseStore())
    try touch(databaseFile)
    #expect(stores.hasDatabaseStore())

    try touch(naviaFile)
    try stores.deleteAll()
    #expect(!stores.hasVault() && !stores.hasDatabaseStore())
    #expect(!exists(naviaFile.deletingLastPathComponent()))
    try stores.deleteAll()
  }

  // MARK: Helpers

  /// Stores what an install leaves: the PIN key, a biometric item, the user's preferences with a
  /// lockout, the security preferences, and the vault, the database and Navia's store.
  private func storeOldInstall() throws {
    keys.seed(Data([1]), account: SecureEnclaveWrapper.keyAccount)
    biometric.seed(Data([2]), account: KeychainBiometricKeyStore.account)
    let preferences = SecurePreferences(keychain: user)
    try preferences.markSetupComplete()
    try preferences.saveString("voice_playback_speed", "1.5")
    try preferences.setPinAttemptInfo(
      PinAttemptRecord(
        failedAttempts: 5, totalFailedAttempts: 5, lockoutEndElapsedMs: 99,
        lockoutDurationMs: 60_000, bootId: "boot-1"))
    try SecurityPreferences(keychain: security).setUserAcknowledgedRisk(true)
    for store in stores {
      #expect(!store.items.isEmpty)
    }
    try touch(vaultFile)
    try touch(databaseFile)
    try touch(naviaFile)
  }
}

/// What the setup flag read answers, for the orphan rule.
private final class SetupFlagAnswer: Sendable {
  enum Answer: Sendable {
    case value(Bool)
    case failure
  }

  private let answer = OSAllocatedUnfairLock(initialState: Answer.value(false))

  func set(_ new: Answer) {
    answer.withLock { $0 = new }
  }

  func read() throws -> Bool {
    switch answer.withLock({ $0 }) {
    case .value(let value): return value
    case .failure: throw KeychainError(status: errSecInteractionNotAllowed)
    }
  }
}

/// `ContainerStores` whose removal fails.
private struct FailingContainerStores: ContainerStores {
  func hasVault() -> Bool { false }

  func hasDatabaseStore() -> Bool { false }

  func deleteAll() throws { throw CocoaError(.fileWriteNoPermission) }
}
