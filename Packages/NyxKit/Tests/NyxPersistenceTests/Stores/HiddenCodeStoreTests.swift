import Foundation
import GRDB
import Testing

@testable import NyxPersistence

/// The one row of `hidden_code`: nyx-android's `HiddenCodeDaoTest`, on a real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
struct HiddenCodeStoreTests {
  private let storage: StoreDatabase
  private let store: HiddenCodeStore

  init() throws {
    storage = try StoreDatabase()
    store = storage.hiddenCodes
  }

  private static func row(_ salt: UInt8, _ tag: UInt8) -> HiddenCodeRecord {
    HiddenCodeRecord(
      salt: Data(repeating: salt, count: 16), tag: Data(repeating: tag, count: 32))
  }

  @Test("no code is set on a new database")
  func emptyByDefault() async throws {
    #expect(try await store.get() == nil)
  }

  @Test("a stored row reads back as written, under id 0")
  func putThenGet() async throws {
    try await store.put(Self.row(1, 2))

    let stored = try #require(try await store.get())
    #expect(stored == Self.row(1, 2))
    #expect(stored.id == 0)
  }

  @Test("a second put replaces the row, and the table keeps one row")
  func putReplaces() async throws {
    try await store.put(Self.row(1, 2))
    try await store.put(Self.row(3, 4))

    #expect(try await store.get() == Self.row(3, 4))
    let rows = try await storage.database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM hidden_code")
    }
    #expect(rows == 1)
  }

  @Test("the salt and tag are stored as blobs")
  func storedAsBlobs() async throws {
    try await store.put(Self.row(1, 2))

    #expect(try await storage.storageClasses("hidden_code", "salt") == ["blob"])
    #expect(try await storage.storageClasses("hidden_code", "tag") == ["blob"])
  }

  @Test("the description names neither the salt nor the tag")
  func descriptionIsBlank() {
    let row = Self.row(1, 2)

    #expect(row.description == "HiddenCodeRecord()")
    #expect(row.debugDescription == "HiddenCodeRecord()")
    #expect(!"\(row)".contains("1"))
  }
}
