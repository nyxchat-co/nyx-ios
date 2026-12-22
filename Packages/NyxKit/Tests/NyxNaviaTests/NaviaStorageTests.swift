import Foundation
import NyxTestSupport
import Testing

@testable import NyxNavia

/// The file protection `NaviaStorage.prepare` asks for, through a `FileManager` that records it:
/// the simulator keeps no protection class, so what it reports cannot show one is missing.
@Suite
struct NaviaStorageTests {
  private let folder = TemporaryFolder("NyxNaviaStorageTests")

  private var storage: NaviaStorage {
    NaviaStorage(directory: folder.url.appending(path: "navia", directoryHint: .isDirectory))
  }

  @Test("a new directory is created with completeUntilFirstUserAuthentication, then given it again")
  func newDirectory() throws {
    let storage = storage
    let fileManager = RecordingFileManager()

    let path = try storage.prepare(fileManager: fileManager)

    let directoryPath = storage.directory.path(percentEncoded: false)
    // The parent is made without a protection of its own
    #expect(
      fileManager.requests == [
        .init(path: folder.url.path(percentEncoded: false), protection: nil),
        .init(path: directoryPath, protection: .completeUntilFirstUserAuthentication),
        .init(path: directoryPath, protection: .completeUntilFirstUserAuthentication),
      ])
    #expect(path == storage.databaseURL.path(percentEncoded: false))
  }

  @Test("an existing directory and each store file in it get completeUntilFirstUserAuthentication")
  func existingDirectory() throws {
    let storage = storage
    try FileManager.default.createDirectory(
      at: storage.directory, withIntermediateDirectories: true)
    let database = storage.databaseURL.path(percentEncoded: false)
    // No -shm, which is skipped
    for path in [database, database + "-wal"] {
      #expect(FileManager.default.createFile(atPath: path, contents: Data()))
    }
    let fileManager = RecordingFileManager()

    _ = try storage.prepare(fileManager: fileManager)

    #expect(
      fileManager.requests == [
        .init(path: folder.url.path(percentEncoded: false), protection: nil),
        .init(
          path: storage.directory.path(percentEncoded: false),
          protection: .completeUntilFirstUserAuthentication),
        .init(path: database, protection: .completeUntilFirstUserAuthentication),
        .init(path: database + "-wal", protection: .completeUntilFirstUserAuthentication),
      ])
  }
}
