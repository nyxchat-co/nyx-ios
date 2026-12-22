import Foundation
import NyxTestSupport
import Testing

@testable import NyxTor

/// `TorDirectories`: where the client's files are, who may read them while the phone is locked, and
/// that they are never in a backup.
@Suite
final class TorDirectoriesTests: @unchecked Sendable {
  private let folder: URL
  private let files = RecordingFileManager()

  init() throws {
    folder = FileManager.default.temporaryDirectory
      .appending(path: "TorDirectoriesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  private func protections(of path: URL) -> [FileProtectionType?] {
    func normal(_ path: String) -> String {
      var path = URL(filePath: path).standardizedFileURL.path(percentEncoded: false)
      while path.count > 1, path.hasSuffix("/") { path.removeLast() }
      return path
    }
    let wanted = normal(path.path(percentEncoded: false))
    return files.requests.filter { normal($0.path) == wanted }.map(\.protection)
  }

  @Test(
    "the directories are tor/state and tor/cache under Application Support, and the paths carry no trailing slash"
  )
  func layout() {
    let directories = TorDirectories.under(folder)

    #expect(directories.root.lastPathComponent == "tor")
    #expect(directories.state.deletingLastPathComponent().lastPathComponent == "tor")
    #expect(directories.statePath.hasSuffix("/tor/state"))
    #expect(directories.cachePath.hasSuffix("/tor/cache"))
  }

  @Test(
    "the class is complete-until-first-user-authentication: the client runs while the phone is locked"
  )
  func protectionClass() {
    #expect(TorDirectories.fileProtection == .completeUntilFirstUserAuthentication)
  }

  @Test("prepare makes each directory with the class and keeps the root out of the backup")
  func prepare() throws {
    let directories = TorDirectories.under(folder)

    try directories.prepare(files)

    for directory in [directories.root, directories.state, directories.cache] {
      #expect(protections(of: directory).contains(.completeUntilFirstUserAuthentication))
      #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }
    #expect(
      try directories.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        == true)
  }

  @Test(
    "protect gives every file and directory under the root the class, again after the client made more"
  )
  func protect() throws {
    let directories = TorDirectories.under(folder)
    try directories.prepare(files)
    let nested = directories.cache.appending(path: "dir/consensus")
    try FileManager.default.createDirectory(
      at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("c".utf8).write(to: nested)

    try directories.protect(files)

    #expect(protections(of: nested) == [.completeUntilFirstUserAuthentication])
    #expect(
      protections(of: nested.deletingLastPathComponent()) == [.completeUntilFirstUserAuthentication]
    )
  }

  @Test("protect with no directory is no error")
  func protectNothing() throws {
    try TorDirectories.under(folder).protect(files)
  }

  @Test("deleteAll removes the directory, and is no error when it is not there")
  func deleteAll() throws {
    let directories = TorDirectories.under(folder)
    try directories.prepare(files)
    try Data("x".utf8).write(to: directories.state.appending(path: "keys"))

    #expect(directories.deleteAll(files))
    #expect(!directories.exists(files))
    #expect(directories.deleteAll(files))
  }
}
