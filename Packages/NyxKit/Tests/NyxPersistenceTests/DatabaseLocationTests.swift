import Foundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// Where the database lives and how its files are kept: Android's file name in
/// `Application Support/db`, out of backups, with the file protection `completeUnlessOpen`.
@Suite(.timeLimit(.minutes(1)))
struct DatabaseLocationTests {
  @Test("the database is nyx_encrypted.db in Application Support/db of the app's container")
  func location() throws {
    let support = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)

    #expect(NyxDatabase.fileName == "nyx_encrypted.db")
    #expect(try NyxDatabase.defaultDirectory() == support.appending(path: "db/"))
  }

  @Test("the directory is excluded from backups and the file is created in it")
  func directoryExcludedFromBackup() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let values = try directory.url.resourceValues(forKeys: [.isExcludedFromBackupKey])

    #expect(values.isExcludedFromBackup == true)
    #expect(database.url == directory.databaseURL)
    #expect(
      FileManager.default.fileExists(atPath: directory.databaseURL.path(percentEncoded: false)))
  }

  @Test("the directory and every database file get completeUnlessOpen")
  func protectionRequested() throws {
    let directory = try TestDirectory()
    let fileManager = RecordingFileManager()
    try NyxDatabase.prepareDirectory(directory.url, fileManager: fileManager)
    let url = directory.databaseURL
    // Made outside the recording file manager, which records a file it makes too
    for suffix in ["", "-wal", "-shm"] {
      #expect(
        FileManager.default.createFile(
          atPath: url.path(percentEncoded: false) + suffix, contents: Data()))
    }

    try NyxDatabase.protectFiles(of: url, fileManager: fileManager)

    let directoryPath = directory.url.path(percentEncoded: false)
    let expected =
      [directoryPath, directoryPath]
      + ["", "-wal", "-shm"].map {
        url.path(percentEncoded: false) + $0
      }
    #expect(fileManager.requests.map(\.path) == expected)
    #expect(fileManager.requests.allSatisfy { $0.protection == .completeUnlessOpen })
  }

  @Test("files that do not exist are skipped")
  func missingFilesSkipped() throws {
    let directory = try TestDirectory()
    let fileManager = RecordingFileManager()
    try NyxDatabase.prepareDirectory(directory.url, fileManager: fileManager)

    try NyxDatabase.protectFiles(of: directory.databaseURL, fileManager: fileManager)

    #expect(fileManager.requests.count == 2)
  }

  @Test("an opened database reports completeUnlessOpen wherever the platform reports a protection")
  func protectionApplied() throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    for path in [
      directory.url.path(percentEncoded: false), database.url.path(percentEncoded: false),
    ] {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      if let protection = attributes[.protectionKey] as? FileProtectionType {
        #expect(protection == .completeUnlessOpen, "\(path)")
      }
    }
  }
}
