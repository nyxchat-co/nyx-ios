import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNavia

/// `NaviaManager` over the real bindings, each manager with a store of its own in a temporary
/// directory: what the fakes of `NaviaManagerTests` cannot show, that the calls reach Navia as it
/// expects them and that its answers mean what the manager takes them to mean.
///
/// `packDirect` wraps nothing in a forward, so the round trip packs a frame for a DID the way the
/// app packs one for its mediator, and the recipient's store unpacks it as it is: with its sender
/// proven and its times set.
///
/// Not ported: `a seed shorter than Navia takes fails initialize with its ValidationError`, as the
/// gate holds seeds of 32 bytes only (`UnwrappedKeys`), and the wipe of the seed copy, which no
/// test can see now that the gate hands out a fresh buffer; `KeyGateTests` and
/// `UnwrappedKeysTests` cover the copies.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct NaviaManagerBindingTests {
  private let folder = TemporaryFolder("NyxNaviaBindingTests")

  /// The origin of a build with no mediator: none of these tests packs a routed frame.
  private static let noMediator = MediatorOriginConfig(origin: nil)

  private func storage(_ name: String) -> NaviaStorage {
    NaviaStorage(directory: folder.url.appending(path: name, directoryHint: .isDirectory))
  }

  private func manager(_ name: String, seed: UInt8) -> NaviaManager {
    NaviaManager(
      keyGate: KeyGate.opened(.testKeys(naviaSeed: [UInt8](repeating: seed, count: 32))),
      mediatorOrigin: Self.noMediator, storage: storage(name))
  }

  @Test("a message packed by one store unpacks in the other, from and to the DIDs they generated")
  func roundTrip() async throws {
    let bob = manager("bob", seed: 2)
    let bobDID = try await bob.generateDid(uri: NaviaFixture.serviceEndpoint)
    let alice = manager("alice", seed: 1)
    let aliceDID = try await alice.generateDid(uri: NaviaFixture.serviceEndpoint)

    let packed = try await alice.packDirect(NaviaFixture.plaintext, from: aliceDID, to: bobDID)
    let unpacked = try await bob.unpackMessageIfOpen(packed)

    #expect(unpacked.id == "m-1")
    #expect(unpacked.msgType == "https://didcomm.org/basicmessage/2.0/message")
    #expect(unpacked.body == "hi")
    #expect(unpacked.from == aliceDID)
    #expect(unpacked.to == [bobDID])
    // Navia sets the times, and unpack returned the message because they are current
    #expect(unpacked.createdTime > 0)
    #expect(unpacked.expiresTime > unpacked.createdTime)
    #expect(aliceDID != bobDID)

    // The IfOpen variants, on the stores both managers opened
    let again = try await alice.packDirectIfOpen("plain text", from: aliceDID, to: bobDID)
    let plain = try await bob.unpackMessageIfOpen(again)
    #expect(plain.body == "plain text")
    #expect(plain.msgType == "https://example.org/protocols/basic/1.0/message")
    #expect(plain.from == aliceDID)
  }

  @Test("a frame for a DID the store does not hold fails to unpack with a DidCommError")
  func unpackForeignFrame() async throws {
    let bob = manager("bob", seed: 2)
    let bobDID = try await bob.generateDid(uri: NaviaFixture.serviceEndpoint)
    let alice = manager("alice", seed: 1)
    let aliceDID = try await alice.generateDid(uri: NaviaFixture.serviceEndpoint)
    let carol = manager("carol", seed: 3)
    _ = try await carol.generateDid(uri: NaviaFixture.serviceEndpoint)
    let packed = try await alice.packDirect(NaviaFixture.plaintext, from: aliceDID, to: bobDID)

    let thrown = await failureOf { _ = try await carol.unpackMessageIfOpen(packed) }

    #expect(thrown is DidCommError, "got \(String(describing: thrown))")
  }

  @Test("after close the IfOpen operations throw NaviaClosedError, and a lazy one reopens it")
  func closeAndReopen() async throws {
    let manager = manager("store", seed: 4)
    try await manager.insert(category: NaviaFixture.category, key: NaviaFixture.key, value: "v1")
    #expect(
      try await manager.getIfOpen(category: NaviaFixture.category, key: NaviaFixture.key) == "v1")

    await manager.close()

    #expect(await manager.isInitialized() == false)
    let closed = await failureOf {
      _ = try await manager.getIfOpen(category: NaviaFixture.category, key: NaviaFixture.key)
    }
    #expect(closed is NaviaClosedError, "got \(String(describing: closed))")
    let value = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)
    #expect(value == "v1")
    #expect(await manager.isInitialized())
  }

  @Test("a new manager opens the store an earlier one wrote, with the same seed")
  func reopenFromDisk() async throws {
    let first = manager("store", seed: 5)
    try await first.insertBatch(category: "c", items: [("a", "1"), ("b", "2")])
    await first.close()

    let second = manager("store", seed: 5)
    let values = try await second.getBatch(category: "c", keys: ["b", "missing", "a"])

    #expect(values.map { [$0.key, $0.value] } == [["b", "2"], ["a", "1"]])
  }

  @Test("entries exported from one store import into a fresh one with the same bytes")
  func exportAndImportEntries() async throws {
    let source = manager("source", seed: 11)
    try await source.insertBatch(category: "c", items: [("a", "1"), ("b", "two")])
    try await source.insert(category: "other", key: "x", value: "y")

    let entries = try await source.exportEntries(category: "c")
    let target = manager("target", seed: 12)
    try await target.importEntries(category: "c", entries: entries)

    #expect(Set(entries.map(\.key)) == ["a", "b"])
    let values = try await target.getBatch(category: "c", keys: ["a", "b"])
    #expect(values.map { [$0.key, $0.value] } == [["a", "1"], ["b", "two"]])
    #expect(try await target.exportEntries(category: "other").isEmpty)
    #expect(try await target.exportEntries(category: "c").count == 2)
  }

  @Test("a whistle DID's registry entry exports as the JSON encoding of its record")
  func whistleRegistryEntryIsStoredEncoded() async throws {
    let manager = manager("whistle", seed: 14)
    let did = try await manager.generateWhistleDid(uri: NaviaFixture.serviceEndpoint)

    let entries = try await manager.exportEntries(category: NaviaManager.whistleAccountsCategory)

    #expect(entries.map(\.key) == [NaviaManager.whistleAccountKey(did)])
    let value = String(decoding: entries.first?.value ?? [], as: UTF8.self)
    #expect(value == #""{\"did\":\"\#(did)\",\"established\":false}""#)
  }

  @Test("importing a key the store already holds fails with a DidCommError")
  func importExistingKey() async throws {
    let source = manager("source", seed: 13)
    try await source.insert(category: "c", key: "a", value: "1")
    let entries = try await source.exportEntries(category: "c")

    let thrown = await failureOf { try await source.importEntries(category: "c", entries: entries) }

    #expect(thrown is DidCommError, "got \(String(describing: thrown))")
  }

  @Test("a wrong seed fails initialize with Navia's DatabaseError and leaves Navia closed")
  func wrongSeed() async throws {
    let first = manager("store", seed: 7)
    try await first.initialize()
    await first.close()
    let second = manager("store", seed: 8)

    let thrown = await failureOf { try await second.initialize() }

    let wrapped = try #require(
      thrown as? NaviaInitializationError, "got \(String(describing: thrown))")
    // By type only: the store's text can quote paths, and the message travels on into state
    #expect(wrapped.message == "Failed to initialize Navia: DatabaseError")
    #expect(await second.isInitialized() == false)
  }

  @Test("a missing entry reads as empty text, and its removal fails with a not-found DatabaseError")
  func missingEntry() async throws {
    let manager = manager("store", seed: 10)

    let value = try await manager.get(category: NaviaFixture.category, key: "missing")
    let thrown = await failureOf {
      try await manager.remove(category: NaviaFixture.category, key: "missing")
    }

    #expect(value.isEmpty)
    let failure = try #require(thrown as? DidCommError, "got \(String(describing: thrown))")
    guard case .DatabaseError = failure else {
      Issue.record("expected a DatabaseError, got \(failure.caseName)")
      return
    }
    #expect(failure.saysNotFound, "Navia no longer words a missing entry as removeDidKeys expects")
  }

  @Test("update replaces a stored value, and insert of a key already stored fails")
  func updateAndDuplicate() async throws {
    let manager = manager("store", seed: 11)
    try await manager.insert(category: "c", key: "k", value: "1")

    try await manager.update(category: "c", key: "k", value: "2")
    let duplicate = await failureOf {
      try await manager.insert(category: "c", key: "k", value: "3")
    }

    #expect(try await manager.get(category: "c", key: "k") == "2")
    #expect(duplicate is DidCommError, "got \(String(describing: duplicate))")
  }

  @Test("removeDidKeysIfOpen deletes the keys generateDid stored, and runs again without failing")
  func removeDidKeys() async throws {
    let bob = manager("bob", seed: 12)
    let bobDID = try await bob.generateDid(uri: NaviaFixture.serviceEndpoint)
    let alice = manager("alice", seed: 13)
    let aliceDID = try await alice.generateDid(uri: NaviaFixture.serviceEndpoint)
    _ = try await alice.packDirect(NaviaFixture.plaintext, from: aliceDID, to: bobDID)

    try await alice.removeDidKeysIfOpen(aliceDID)
    // Both keys are gone now, so this run finds neither
    try await alice.removeDidKeysIfOpen(aliceDID)

    // Navia's own answer for each of them: a DatabaseError saying not found. The store's get
    // refuses these names, which hold a `.` and a `#`; its remove takes them.
    for fragment in NaviaManager.generatedKeyFragments {
      let thrown = await failureOf {
        try await alice.removeIfOpen(
          category: NaviaManager.secretCategory, key: "\(aliceDID)#\(fragment)")
      }
      let failure = try #require(thrown as? DidCommError, "\(fragment) was still stored")
      guard case .DatabaseError = failure else {
        Issue.record("expected a DatabaseError, got \(failure.caseName)")
        continue
      }
      #expect(failure.saysNotFound)
    }
    let thrown = await failureOf {
      _ = try await alice.packDirect(NaviaFixture.plaintext, from: aliceDID, to: bobDID)
    }
    #expect(thrown is DidCommError, "a DID without keys still packed")
  }

  @Test("the store is navia.db in its directory, out of backups, protected from the first unlock")
  func storeOnDisk() async throws {
    let manager = manager("store", seed: 14)

    try await manager.initialize()

    let directory = storage("store").directory
    let database = directory.appending(path: "navia.db", directoryHint: .notDirectory)
    #expect(FileManager.default.fileExists(atPath: database.path(percentEncoded: false)))
    let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
    expectProtection(of: directory)
    expectProtection(of: database)
  }

  @Test("preparing a directory that exists gives it the protection and the backup exclusion")
  func prepareExistingDirectory() throws {
    let storage = storage("existing")
    try FileManager.default.createDirectory(
      at: storage.directory, withIntermediateDirectories: true)

    let path = try storage.prepare()

    #expect(path == storage.directory.appending(path: "navia.db").path(percentEncoded: false))
    let values = try storage.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
    expectProtection(of: storage.directory)
  }

  @Test("the app's store lives in navia under Application Support, in the app's own container")
  func applicationSupportLocation() {
    let storage = NaviaStorage.applicationSupport

    #expect(
      storage.directory
        == URL.applicationSupportDirectory.appending(path: "navia", directoryHint: .isDirectory))
    #expect(storage.databaseURL.lastPathComponent == "navia.db")
    #expect(storage.databaseURL.deletingLastPathComponent() == storage.directory)
  }

  /// `completeUntilFirstUserAuthentication` on `url`, on a device. The simulator keeps no
  /// protection class, and reports none; `NaviaStorageTests` pins what the storage asks for.
  private func expectProtection(
    of url: URL, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let attributes = try? FileManager.default.attributesOfItem(
      atPath: url.path(percentEncoded: false))
    let protection = attributes?[.protectionKey] as? FileProtectionType
    #if targetEnvironment(simulator)
      #expect(
        protection == nil || protection == .completeUntilFirstUserAuthentication,
        sourceLocation: sourceLocation)
    #else
      #expect(protection == .completeUntilFirstUserAuthentication, sourceLocation: sourceLocation)
    #endif
  }
}
