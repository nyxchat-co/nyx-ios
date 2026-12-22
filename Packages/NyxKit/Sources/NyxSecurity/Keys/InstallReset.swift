import Foundation

/// Empties what an earlier install of the app left behind, as deleting the app empties its stores
/// on Android.
///
/// nyx-android ships with `android:allowBackup="false"`, so deleting the app deletes its Keystore
/// keys, its vault, its databases and its preferences, and an install after that starts at
/// onboarding. Deleting an iOS app leaves its Keychain items behind: without this reset, a new
/// install would find the old install's setup flag, PIN record and lockout, mediator DID and keys,
/// in a new container with no vault, no database and no Navia store.
///
/// An install is new when its container holds no marker file (`markerFileName` in Application
/// Support), which goes with the app. Whether a file exists can be told before the device's first
/// unlock too, where `UserDefaults` reads back empty, so a launch then is never taken for a new
/// install. The reset deletes the vault, the database and Navia's store, empties every Keychain
/// service of the app (the biometric one among them) and then writes the marker. A reset a crash
/// cut short wrote no marker, so the next start does it again; the vault goes first, so a start
/// that finds a vault finds a container no reset has begun on.
///
/// - A vault in the container is never wiped: it is this install's, and its Keychain items go
///   with it. A container with a vault and no marker only gets the marker.
/// - A marker with no vault is an orphan when the container still holds a store of the database
///   or Navia, or the setup flag reads true: the container lost its vault (the file is excluded
///   from backup, so a restore carries the marker and the stores without it), and no PIN can open
///   the stores any more. The marker is removed and the reset runs. A setup flag that cannot be
///   read, as before the first unlock, decides nothing and wipes nothing.
///
/// What lives outside this module's services is erased by `alsoErasing`, which runs after them: the
/// device push keys and the push state (`AppPlatform.erasePushKeysAndState()`), which an earlier
/// install's items would otherwise leave in the shared Keychain group the notification service
/// extension reads.
///
/// The composition root calls `resetIfNewInstall()` at app start, before it makes any store of
/// this module.
public struct InstallReset: Sendable {
  /// The Keychain service of every store of this module, each of which the reset empties.
  public static let services = [
    SecureEnclavePinKey.keychainService,
    KeychainBiometricKeyStore.service,
    SecurePreferences.keychainService,
    SecurityPreferences.keychainService,
    KeychainSessionTicket.service,
  ]

  /// The name of the marker file in the app container's Application Support directory.
  public static let markerFileName = "com.nyx.nyxchat.keychain-install"

  /// The stores the reset empties.
  let stores: [any KeychainStoring]

  /// Whether this install has been marked.
  let marker: any InstallMarking

  /// The vault, the database and Navia's store in the container.
  let containerStores: any ContainerStores

  /// Whether the setup flag reads true; throws when it cannot be read.
  let setupFlag: @Sendable () throws -> Bool

  /// What the reset erases beyond the module's own stores: the keys and state of the push.
  let alsoErasing: @Sendable () throws -> Void

  /// The services of `services` in `accessGroup`, the marker and the stores in the app
  /// container's Application Support directory, and what `alsoErasing` erases after them.
  public init(accessGroup: String, alsoErasing: @escaping @Sendable () throws -> Void) {
    let preferences = SecurePreferences(accessGroup: accessGroup)
    self.init(
      stores: Self.services.map { KeychainStore(service: $0, accessGroup: accessGroup) },
      marker: FileInstallMarker(
        url: URL.applicationSupportDirectory.appending(path: Self.markerFileName)),
      containerStores: FileContainerStores(root: URL.applicationSupportDirectory),
      setupFlag: { try preferences.isSetupComplete() },
      alsoErasing: alsoErasing
    )
  }

  /// `stores` to empty, `marker` for the install, `containerStores` for the files, `setupFlag`
  /// for the orphan rule and `alsoErasing` for the rest, for tests.
  init(
    stores: [any KeychainStoring],
    marker: any InstallMarking,
    containerStores: any ContainerStores,
    setupFlag: @escaping @Sendable () throws -> Bool,
    alsoErasing: @escaping @Sendable () throws -> Void = {}
  ) {
    self.stores = stores
    self.marker = marker
    self.containerStores = containerStores
    self.setupFlag = setupFlag
    self.alsoErasing = alsoErasing
  }

  /// Resets when the container holds no marker, or a marker that is an orphan: true when it did,
  /// false when the install was left as it is.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses a removal, or what a file removal or
  ///   writing the marker throws. The marker is not written then, so the next call resets again:
  ///   the app makes no store of this module until a call returns.
  @discardableResult
  public func resetIfNewInstall() throws -> Bool {
    let hasVault = containerStores.hasVault()
    if marker.exists() {
      guard !hasVault, isOrphan() else { return false }
      try marker.remove()
    } else if hasVault {
      try marker.create()
      return false
    }

    try erase()
    try marker.create()
    return true
  }

  /// Deletes the vault, the database and Navia's store, then empties every Keychain service of
  /// `services`, then runs `alsoErasing`, and leaves the marker as it is: what the device wipe of an account that moved to
  /// another phone does (`DeviceWipeImpl`). The vault goes first, as in a reset, so a start that
  /// finds one finds a container no erase has begun on.
  ///
  /// - Throws: what a file removal throws and `KeychainError` when the Keychain refuses a removal;
  ///   what was removed stays removed, and a second call finishes it.
  public func erase() throws {
    try containerStores.deleteAll()
    for store in stores {
      try store.deleteAll()
    }
    try alsoErasing()
  }

  /// Whether the container holds a store no vault opens, or the setup flag says an install was
  /// set up: the marker with no vault of an install that lost its vault.
  private func isOrphan() -> Bool {
    if containerStores.hasDatabaseStore() { return true }
    return (try? setupFlag()) == true
  }
}

/// The marker of an install, which goes with the app container.
protocol InstallMarking: Sendable {
  /// Whether the marker is there.
  func exists() -> Bool

  /// Writes the marker.
  ///
  /// - Throws: when it cannot be written.
  func create() throws

  /// Removes the marker; nothing happens when there is none.
  ///
  /// - Throws: when it cannot be removed.
  func remove() throws
}

/// `InstallMarking` as an empty file at `url`.
struct FileInstallMarker: InstallMarking {
  /// Where the file is.
  let url: URL

  func exists() -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  /// Writes the file, and its directory when there is none.
  func create() throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: url, options: .atomic)
  }

  func remove() throws {
    guard exists() else { return }
    try FileManager.default.removeItem(at: url)
  }
}

/// What an install keeps in its container's Application Support directory besides the marker: the
/// vault, the database and Navia's store.
protocol ContainerStores: Sendable {
  /// Whether the vault file is there.
  func hasVault() -> Bool

  /// Whether the database or Navia's store has a file.
  func hasDatabaseStore() -> Bool

  /// Removes the vault's directory, and then the database's and Navia's; nothing happens for one
  /// that is not there.
  ///
  /// - Throws: when a removal fails; what was removed stays removed.
  func deleteAll() throws
}

/// `ContainerStores` under `root`, the directories `KeyVault.directoryName`, `db` and `navia`.
struct FileContainerStores: ContainerStores {
  /// The directory of the three, the app's Application Support directory.
  let root: URL

  /// The database's directory.
  static let databaseDirectoryName = "db"

  /// Navia's directory.
  static let naviaDirectoryName = "navia"

  /// The vault first: a start that finds one finds a container no reset has begun on.
  static let directoryNames = [
    KeyVault.directoryName, databaseDirectoryName, naviaDirectoryName,
  ]

  func hasVault() -> Bool {
    exists(
      root.appending(path: KeyVault.directoryName, directoryHint: .isDirectory)
        .appending(path: KeyVault.fileName, directoryHint: .notDirectory))
  }

  func hasDatabaseStore() -> Bool {
    let files = [
      (Self.databaseDirectoryName, "nyx_encrypted.db"), (Self.naviaDirectoryName, "navia.db"),
    ]
    return files.contains { directory, name in
      exists(
        root.appending(path: directory, directoryHint: .isDirectory)
          .appending(path: name, directoryHint: .notDirectory))
    }
  }

  func deleteAll() throws {
    for name in Self.directoryNames {
      let directory = root.appending(path: name, directoryHint: .isDirectory)
      guard exists(directory) else { continue }
      try FileManager.default.removeItem(at: directory)
    }
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }
}
