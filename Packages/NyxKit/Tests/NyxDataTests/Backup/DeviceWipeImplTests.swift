import Foundation
import NyxFoundation
import NyxSecurity
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxSecurity

/// `DeviceWipeImpl`. Ported from nyx-android's `DeviceWipeImplTest`: its directories are the
/// app's, its keystore is the Keychain and the vault, and the in-memory state follows the files.
@Suite(.timeLimit(.minutes(1)))
struct DeviceWipeImplTests {
  private let folder = TemporaryFolder("DeviceWipeImplTests")
  private let timeline = Timeline()

  private func directory(_ name: String, _ files: String...) throws -> URL {
    let directory = folder.url.appending(path: name, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for file in files {
      let url = directory.appending(path: file)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("x".utf8).write(to: url)
    }
    return directory
  }

  private func contents(of directory: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
  }

  private func wipe(
    closeStores: @escaping @Sendable () async throws -> Void = {},
    directories: [URL],
    erase: @escaping @Sendable () throws -> Void = {},
    resetState: @escaping @Sendable () -> Void = {},
    onErased: @escaping @Sendable () -> Void = {}
  ) -> DeviceWipeImpl {
    DeviceWipeImpl(
      closeStores: closeStores, directories: { directories }, erase: erase,
      resetState: resetState, onErased: onErased, fileManager: .default)
  }

  @Test("closes the stores, empties every directory, then erases the keys, in that order")
  func closesEmptiesThenErases() async throws {
    let attachments = try directory("attachments", "a.nyxb", "nested/b.nyxb")
    let tmp = try directory("tmp", "v.mp4")
    let timeline = timeline
    let wipe = wipe(
      closeStores: { timeline.record("close") },
      directories: [attachments, tmp],
      erase: {
        timeline.record("erase")
      },
      resetState: { timeline.record("reset") })

    try await wipe.wipe()

    #expect(timeline.events == ["close", "erase", "reset"])
    #expect(contents(of: attachments).isEmpty)
    #expect(contents(of: tmp).isEmpty)
  }

  @Test("the directories are kept, empty")
  func directoriesStayAsEmptyDirectories() async throws {
    let attachments = try directory("attachments", "a.nyxb")

    try await wipe(directories: [attachments]).wipe()

    var isDirectory: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: attachments.path, isDirectory: &isDirectory))
    #expect(isDirectory.boolValue)
  }

  @Test("the files are gone before the keys are erased")
  func filesGoBeforeKeys() async throws {
    let attachments = try directory("attachments", "a.nyxb")
    let filesLeftAtErase = OSAllocatedUnfairLock(initialState: [String]())
    let wipe = wipe(
      directories: [attachments],
      erase: {
        filesLeftAtErase.withLock {
          $0 = (try? FileManager.default.contentsOfDirectory(atPath: attachments.path)) ?? ["?"]
        }
      })

    try await wipe.wipe()

    #expect(filesLeftAtErase.withLock { $0 }.isEmpty)
  }

  @Test("a store that fails to close does not stop the files and the keys going")
  func failedCloseDoesNotStopTheErase() async throws {
    let attachments = try directory("attachments", "a.nyxb")
    let erased = OSAllocatedUnfairLock(initialState: false)
    let wipe = wipe(
      closeStores: { throw TestFailure("busy") }, directories: [attachments],
      erase: { erased.withLock { $0 = true } })

    try await wipe.wipe()

    #expect(contents(of: attachments).isEmpty)
    #expect(erased.withLock { $0 })
  }

  @Test("a missing directory is skipped")
  func missingDirectoryIsSkipped() async throws {
    try await wipe(directories: [folder.url.appending(path: "never-created")]).wipe()
  }

  @Test("a key erase that fails reaches the caller, and the state is reset all the same")
  func failedEraseReachesTheCaller() async throws {
    let reset = OSAllocatedUnfairLock(initialState: false)
    let wipe = wipe(
      directories: [], erase: { throw TestFailure("keychain") },
      resetState: { reset.withLock { $0 = true } })

    await #expect(throws: TestFailure.self) { try await wipe.wipe() }

    #expect(reset.withLock { $0 })
  }

  @Test("the state that outlives a failed erase is kept, and let go once an erase succeeds")
  func onErasedRunsOnlyAfterASuccess() async throws {
    let erased = OSAllocatedUnfairLock(initialState: 0)
    let failing = OSAllocatedUnfairLock(initialState: true)
    let wipe = wipe(
      directories: [],
      erase: { if failing.withLock({ $0 }) { throw TestFailure("keychain") } },
      onErased: { erased.withLock { $0 += 1 } })

    await #expect(throws: TestFailure.self) { try await wipe.wipe() }
    #expect(erased.withLock { $0 } == 0)

    failing.withLock { $0 = false }
    try await wipe.wipe()
    #expect(erased.withLock { $0 } == 1)
  }

  @Test("a directory that cannot be emptied still lets the keys go, and reaches the caller")
  func failedDirectoryStillErasesKeys() async throws {
    let locked = try directory("locked", "a")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: locked.path)
    }
    let erased = OSAllocatedUnfairLock(initialState: false)
    let wipe = wipe(directories: [locked], erase: { erased.withLock { $0 = true } })

    await #expect(throws: (any Error).self) { try await wipe.wipe() }

    #expect(erased.withLock { $0 })
  }

  @Test("the public init erases the install's stores and then the extra keys")
  func publicInitErasesTheInstall() async throws {
    let keychain = PreferencesKeychain()
    try keychain.write(Data([1]), account: "a")
    let vault = folder.url.appending(path: KeyVault.directoryName)
    try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
    let installReset = InstallReset(
      stores: [keychain], marker: NoMarker(),
      containerStores: FileContainerStores(root: folder.url), setupFlag: { false })
    let timeline = timeline
    let wipe = DeviceWipeImpl(
      closeStores: {}, directories: { [] }, installReset: installReset,
      eraseKeys: { timeline.record("extra") }, resetState: { timeline.record("reset") },
      onErased: { timeline.record("erased") })

    try await wipe.wipe()

    #expect(keychain.items.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: vault.path))
    #expect(timeline.events == ["extra", "reset", "erased"])
  }

  @Test("the public init still erases the extra keys when the install's stores fail")
  func publicInitErasesExtraKeysAfterAFailure() async throws {
    let keychain = PreferencesKeychain()
    keychain.refuseEverything(true)
    let installReset = InstallReset(
      stores: [keychain], marker: NoMarker(),
      containerStores: FileContainerStores(root: folder.url), setupFlag: { false })
    let timeline = timeline
    let wipe = DeviceWipeImpl(
      closeStores: {}, directories: { [] }, installReset: installReset,
      eraseKeys: { timeline.record("extra") }, resetState: { timeline.record("reset") },
      onErased: { timeline.record("erased") })

    await #expect(throws: (any Error).self) { try await wipe.wipe() }

    #expect(timeline.events == ["extra", "reset"], "no `onErased` after a failed erase")
  }
}

/// An install marker that is never there and takes no write, as the erase touches no marker.
private struct NoMarker: InstallMarking {
  func exists() -> Bool { false }
  func create() throws { Issue.record("an erase writes no marker") }
  func remove() throws { Issue.record("an erase removes no marker") }
}
