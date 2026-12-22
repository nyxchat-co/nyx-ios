import Foundation
import NyxFoundation

/// Where the Tor client keeps its state and its cache: `Application Support/tor/{state,cache}`,
/// out of the backup, with the file protection of the app's other private files. The port of
/// nyx-android's `TorDirectories` (`noBackupFilesDir/tor/{state,cache}`).
///
/// Arti keeps its guard selection and its keys in `state`, and the network's consensus in `cache`;
/// neither is for any other app or for a backup of this phone.
struct TorDirectories: Sendable, Equatable {
  /// What every directory and file of the client gets: Android's equivalent of its credential
  /// encrypted storage, readable from the first unlock after a boot. The client opens and creates
  /// files for as long as it runs, and a class that fails every open while the phone is locked
  /// (`.complete`, `.completeUnlessOpen`) would break a directory manager that reopens its cache
  /// after the screen locks.
  static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication

  let root: URL
  let state: URL
  let cache: URL

  /// The directories under `applicationSupport`.
  static func under(_ applicationSupport: URL) -> TorDirectories {
    let root = applicationSupport.appending(path: "tor", directoryHint: .isDirectory)
    return TorDirectories(
      root: root, state: root.appending(path: "state", directoryHint: .isDirectory),
      cache: root.appending(path: "cache", directoryHint: .isDirectory))
  }

  /// The state directory as the native client takes it: a path with no trailing slash.
  var statePath: String { Self.path(of: state) }

  /// The cache directory as the native client takes it: a path with no trailing slash.
  var cachePath: String { Self.path(of: cache) }

  private static func path(of directory: URL) -> String {
    var path = directory.path(percentEncoded: false)
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// Whether the Tor directory exists.
  func exists(_ fileManager: FileManager) -> Bool {
    fileManager.fileExists(atPath: root.path(percentEncoded: false))
  }

  /// Makes the directories, with the protection class, and keeps the root out of the backup.
  func prepare(_ fileManager: FileManager) throws {
    for directory in [root, state, cache] {
      try fileManager.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.protectionKey: Self.fileProtection])
    }
    try protect(fileManager)
  }

  /// Gives the protection class to the root, to every directory and file under it, and the backup
  /// exclusion to the root. Run after the client has made its files, since a file it makes takes
  /// the class the process gives it, not necessarily this one. Nothing to do when there is no Tor
  /// directory.
  func protect(_ fileManager: FileManager) throws {
    guard exists(fileManager) else { return }
    var paths = [root.path(percentEncoded: false)]
    if let walker = fileManager.enumerator(atPath: paths[0]) {
      for case let relative as String in walker {
        paths.append(root.appending(path: relative).path(percentEncoded: false))
      }
    }
    for path in paths {
      do {
        try fileManager.setAttributes([.protectionKey: Self.fileProtection], ofItemAtPath: path)
      } catch let error as CocoaError where error.code == .fileNoSuchFile {
        // A file the client made and removed since the walk began has nothing to protect.
        continue
      }
    }
    try root.excludeFromBackup()
  }

  /// Deletes the whole Tor directory. Whether it is gone afterwards.
  func deleteAll(_ fileManager: FileManager) -> Bool {
    try? fileManager.removeItem(at: root)
    return !exists(fileManager)
  }
}
