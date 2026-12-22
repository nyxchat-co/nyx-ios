import Foundation
import NyxFoundation

/// Where Navia keeps its Askar store: nyx-android's `File(context.filesDir, "navia.db")`, the app's
/// private storage, which is `Library/Application Support/navia/navia.db` in the app's own
/// container on iOS (never the app group's, which the notification service extension reads).
///
/// The directory is excluded from backups and has the file protection
/// `completeUntilFirstUserAuthentication`, what Android's credential-encrypted `filesDir` gives:
/// the store's files can be opened from the first unlock after the device starts, also while it is
/// locked. Askar's pool opens SQLite connections as it goes: it closes a connection idle for 10
/// minutes, or open for 30, and opens another in its place, and opens more when calls overlap.
/// Under `completeUnlessOpen` each of those opens would fail while the device is locked, in the
/// background time a session keeps after a device lock. The files Askar creates in the directory
/// (the database, its `-wal` and `-shm` files) take the directory's protection class when they are
/// created.
struct NaviaStorage: Sendable {
  /// The store's file in `directory`.
  static let databaseFileName = "navia.db"

  /// The suffixes of the store's files: the database, and the `-wal` and `-shm` files SQLite keeps
  /// beside it in Askar's WAL journal mode.
  static let fileSuffixes = ["", "-wal", "-shm"]

  /// The file protection of the directory and of each file in it.
  static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication

  /// The directory the store lives in.
  let directory: URL

  /// The app's: `navia` in its Application Support directory.
  static var applicationSupport: NaviaStorage {
    let directory = URL.applicationSupportDirectory
      .appending(path: "navia", directoryHint: .isDirectory)
    return NaviaStorage(directory: directory)
  }

  /// The store's file.
  var databaseURL: URL {
    directory.appending(path: Self.databaseFileName, directoryHint: .notDirectory)
  }

  /// Makes the directory when it is missing, with its parents, and gives it the file protection
  /// and the backup exclusion again when it exists, so a directory an earlier run made without
  /// them gets them. Each of the store's files that exists gets the file protection too, so a file
  /// an earlier run created under another protection gets this one.
  ///
  /// - Parameter fileManager: What makes the directory and sets the file protection.
  /// - Returns: The store file's path, for Navia.
  /// - Throws: What the file system throws when it cannot make the directory or set the
  ///   protection or the exclusion.
  func prepare(fileManager: FileManager = .default) throws -> String {
    let parent = directory.deletingLastPathComponent()
    try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
    let directoryPath = directory.path(percentEncoded: false)
    if !fileManager.fileExists(atPath: directoryPath) {
      try fileManager.createDirectory(
        at: directory, withIntermediateDirectories: false,
        attributes: [.protectionKey: Self.fileProtection])
    }
    try fileManager.setAttributes(
      [.protectionKey: Self.fileProtection], ofItemAtPath: directoryPath)
    try directory.excludeFromBackup()
    let databasePath = databaseURL.path(percentEncoded: false)
    for suffix in Self.fileSuffixes where fileManager.fileExists(atPath: databasePath + suffix) {
      try fileManager.setAttributes(
        [.protectionKey: Self.fileProtection], ofItemAtPath: databasePath + suffix)
    }
    return databasePath
  }
}
