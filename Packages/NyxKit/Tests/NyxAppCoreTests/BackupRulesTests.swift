import Foundation
import NyxData
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxPushCore
import NyxShareCore
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxAttachments
@testable import NyxNavia
@testable import NyxPersistence
@testable import NyxPush
@testable import NyxSecurity

/// Ported from nyx-android's `BackupRulesTest`, its first three cases under their names there: no
/// app data leaves the device through a backup or onto a new iPhone.
///
/// Android's rules are two XML files that exclude every storage domain. iOS has no such file: each
/// store excludes its own directory from iCloud and computer backups (`isExcludedFromBackup`) as it
/// makes it, and the Keychain's items are `ThisDeviceOnly`, which no backup restores onto another
/// device and no transfer moves. Whether a direct transfer from iPhone to iPhone leaves the
/// excluded directories behind as a backup does is on the device checklist. So here the "domains" are the stores' directories, each made by
/// the store's own code in a folder of the test's: the database, Navia, the key vault, the attachments and their
/// `tmp/`, the exports, the picks, the organisation directory's cache, the notification prompt's
/// marker, the app lock's record and, in the app group, the push state and the staged share. The ratchet over the
/// sources holds the list to every place the app writes, so a new store joins it on purpose.
///
/// Two things are backed up on purpose and are no store's: `InstallReset`'s marker in
/// Application Support, which a restore must keep with the Keychain items it goes with, and the
/// language picked in the app, in the app group's defaults (docs/parity.md, Platform differences,
/// Backups). Android's fourth case, the `full-backup-content` file of API 30 and below, is not
/// portable: iOS has one exclusion for every version and both kinds of backup.
@Suite(.timeLimit(.minutes(1)))
struct BackupRulesTests {
  private let folder = TemporaryFolder("BackupRulesTests")
  private let elsewhere = TemporaryFolder("BackupRulesTestsSource")

  /// The app's own `Library/Application Support`.
  private var support: URL {
    folder.url.appending(path: "Application Support", directoryHint: .isDirectory)
  }

  /// The app group's `Library/Application Support`, where the push state lives.
  private var group: URL {
    folder.url.appending(path: "group/Library/Application Support", directoryHint: .isDirectory)
  }

  @Test("cloud backup excludes every domain and includes nothing")
  func cloudBackupExcludesEveryDomain() async throws {
    let directories = try await writeEveryStore()

    for directory in directories {
      #expect(try isExcluded(directory), "\(directory.lastPathComponent)")
    }
    #expect(try notExcluded(under: support) == [])
    #expect(try notExcluded(under: group) == [])
  }

  @Test("device transfer excludes every domain and includes nothing")
  func deviceTransferExcludesEveryDomain() throws {
    // The Keychain: every item is this device's only, and none syncs through iCloud Keychain
    let accessible = try SourceScan.references(matching: /\bkSecAttrAccessible\w+/)
    #expect(accessible.count >= 4, "\(accessible)")
    #expect(accessible.filter { !$0.hasSuffix("ThisDeviceOnly") } == [])
    let synchronizable = try SourceScan.references(
      matching: /\bkSecAttrSynchronizable\w*\s+as\s+String\]?\s*[:=]\s*\w+/)
    #expect(synchronizable.count >= 2, "\(synchronizable)")
    #expect(synchronizable.filter { !$0.hasSuffix(": false") && !$0.hasSuffix("= false") } == [])
    #expect(
      try SourceScan.files(matching: /\bkSecAttrSynchronizableAny\b|\bkCFBooleanTrue\b/) == [])
  }

  @Test("data extraction rules hold only the cloud-backup and device-transfer sections")
  func rulesHoldOnlyTheStores() throws {
    let naming = try SourceScan.files(
      matching: /\b(?:applicationSupportDirectory|containerURL|libraryDirectory|homeDirectory)\b/
    ).union(
      try SourceScan.files(
        matching: /\b(?:cachesDirectory|documentsDirectory|temporaryDirectory|NS\w+Directory)\b/))
    #expect(naming == Self.excludingStores.union(Self.handingOn))

    let excluding = try SourceScan.files(matching: /\.excludeFromBackup\(\)/)
    #expect(excluding == Self.excludingStores.union(Self.excludingElsewhere))
    #expect(
      try SourceScan.files(matching: /\bisExcludedFromBackup\s*=\s*true\b/)
        == ["Packages/NyxCore/Sources/NyxFoundation/Files/URLBackupExclusion.swift"])
  }

  // MARK: - The sources

  /// The stores that name a container's directory and exclude what they make in it from backups.
  static let excludingStores: Set<String> = [
    "Packages/NyxKit/Sources/NyxPersistence/Database/NyxDatabase.swift",
    "Packages/NyxKit/Sources/NyxNavia/NaviaStorage.swift",
    "Packages/NyxKit/Sources/NyxSecurity/Keys/KeyVault.swift",
    "Packages/NyxKit/Sources/NyxAttachments/Store/AttachmentFileStore.swift",
    "Packages/NyxKit/Sources/NyxAttachments/Export/ExportDirectory.swift",
    "Packages/NyxKit/Sources/NyxData/Directory/OrgDirectoryCache.swift",
    "Packages/NyxLogic/Sources/NyxPushCore/PushStateStore.swift",
    "Packages/NyxLogic/Sources/NyxShareCore/ShareInbox.swift",
  ]

  /// The sources that set the exclusion on a directory the composition root hands them, naming no
  /// container's directory themselves. The restore's staging directory is `BackupImporter`'s, and
  /// `BackupArchiveTests` checks it.
  static let excludingElsewhere: Set<String> = [
    "Packages/NyxKit/Sources/NyxData/Diag/CrashSlot.swift",
    "Packages/NyxKit/Sources/NyxData/Diag/DiagReporter.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Attachments/PickedFiles.swift",
    "Packages/NyxKit/Sources/NyxPush/Notifications/NotificationAccessRepositoryImpl.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Lifecycle/AppLockLifecycle.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/FilePresenceStateStore.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Presence/FilePushAllowedMirror.swift",
    "Packages/NyxKit/Sources/NyxBackup/BackupImporter.swift",
    "Packages/NyxKit/Sources/NyxTor/TorDirectories.swift",
    "Packages/NyxKit/Sources/NyxWake/WakeTagStore.swift",
  ]

  /// The sources that name a container's directory but make nothing in it themselves: the
  /// composition root, which hands Application Support to the stores (and, in `AppContainer+Backup`,
  /// to the erased-phone note, the restore's staging and the wipe's directories); the install
  /// marker, which is backed up on purpose; and the UI tests' launch hook, which empties the
  /// container; the storage footprint, which only measures the database's, the caches' and
  /// `tmp/`'s files; and the chat's paste staging, which writes one image into a folder of the
  /// system's `tmp/` (never backed up) and removes the folder at once.
  static let handingOn: Set<String> = [
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppPlatform.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer+Attachments.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer+Backup.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer+Diag.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer+Network.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer+Wake.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/UITestLaunch.swift",
    "Packages/NyxKit/Sources/NyxData/Storage/StorageFootprint.swift",
    "Packages/NyxKit/Sources/FeatureChat/ChatViewModel+Attachments.swift",
    "Packages/NyxKit/Sources/NyxSecurity/Keys/InstallReset.swift",
  ]

  // MARK: - The stores

  /// Has every store make its directory and write into it, as the app does, and returns the
  /// directories (and the one file) each excludes.
  private func writeEveryStore() async throws -> [URL] {
    let database = support.appending(path: "db", directoryHint: .isDirectory)
    try NyxDatabase.prepareDirectory(database)

    let navia = NaviaStorage(
      directory: support.appending(path: "navia", directoryHint: .isDirectory))
    _ = try navia.prepare()

    let vault = KeyVault(
      directory: support.appending(path: KeyVault.directoryName, directoryHint: .isDirectory),
      strayStores: { [] }, pinKek: PinKek(argon2: ConstantArgon2(), macKey: ConstantMacKey()),
      keyGate: KeyGate())
    try await vault.create(pin: "123456")

    let files = AttachmentFileStore(referencedFileNames: { [] }, directory: support)
    let attachment = try files.fileFor(files.newLocalFileName())
    try Data([1]).write(to: attachment)
    let tmp = try files.newTmpFile()

    let exports = ExportDirectory(
      directory: support.appending(path: "tmp/exports", directoryHint: .isDirectory),
      clock: ContinuousClock(), wallNow: { Date() }, elapsedRealtime: { .zero })
    let export = try exports.newFile("txt")

    let picks = PickedFiles(baseDirectory: support)
    let source = elsewhere.url.appending(path: "photo.jpg")
    try FileManager.default.createDirectory(at: elsewhere.url, withIntermediateDirectories: true)
    try Data([2]).write(to: source)
    let pick = try picks.copyForStaging(source, pathExtension: "jpg")

    let cacheDirectory = support.appending(path: "directory", directoryHint: .isDirectory)
    #expect(
      await UITestLaunch.seedDirectory(
        Data(try DirectoryFixture.directoryBody().utf8),
        into: UITestLaunch.directoryCache(in: cacheDirectory), clock: SystemClock()))

    try await NotificationAccessRepositoryImpl(
      center: QuietNotificationCenter(), baseDirectory: support
    ).markPermissionRequested()

    FileAppLockBackgroundStore(directory: support).save(Date())

    let push = PushStateStore(baseDirectory: group)
    try push.makeDirectory()
    _ = try push.update { state in
      var changed = state
      changed.token = "token"
      return changed
    }

    let share = ShareInbox(baseDirectory: group)
    try share.stage(text: "shared", files: [])

    return [
      group.appending(path: "share", directoryHint: .isDirectory),
      database, navia.directory, vault.vaultURL.deletingLastPathComponent(),
      attachment.deletingLastPathComponent(),
      tmp.deletingLastPathComponent(), export.deletingLastPathComponent(),
      pick.deletingLastPathComponent(), cacheDirectory,
      support.appending(path: NotificationAccessRepositoryImpl.notificationsDirectory),
      support.appending(path: FileAppLockBackgroundStore.fileName), push.directory,
    ]
  }

  /// Whether `url` is excluded from backups, read afresh.
  private func isExcluded(_ url: URL) throws -> Bool {
    let fresh = URL(filePath: url.path(percentEncoded: false))
    return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
      == true
  }

  /// The items under `root`, relative to it, that a backup would carry: neither they nor a folder
  /// between them and `root` is excluded.
  private func notExcluded(under root: URL) throws -> [String] {
    let base = root.resolvingSymlinksInPath().path(percentEncoded: false)
    let items = try #require(
      FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var carried: [String] = []
    for case let item as URL in items {
      var url = item.resolvingSymlinksInPath()
      var excluded = false
      while url.path(percentEncoded: false).count > base.count {
        if try isExcluded(url) {
          excluded = true
          break
        }
        url = url.deletingLastPathComponent()
      }
      if !excluded {
        let path = item.resolvingSymlinksInPath().path(percentEncoded: false)
        carried.append(String(path.dropFirst(base.count)))
      }
    }
    return carried.sorted()
  }
}

/// An Argon2id that answers one fixed key, for a vault made only to see where it is stored.
private struct ConstantArgon2: Argon2Kdf {
  func derive(secret: SecretBytes, salt: [UInt8], params: Argon2Params) async throws -> SecretBytes
  {
    SecretBytes(copying: [UInt8](repeating: 7, count: 32))
  }
}

/// A PIN key that macs to one fixed answer.
private struct ConstantMacKey: PinMacKey {
  func macCreatingKey(_ data: SecretBytes) throws -> SecretBytes {
    SecretBytes(copying: [UInt8](repeating: 9, count: 32))
  }

  func macWithExistingKey(_ data: SecretBytes) throws -> SecretBytes? {
    SecretBytes(copying: [UInt8](repeating: 9, count: 32))
  }

  func destroyKey() throws {}
}
