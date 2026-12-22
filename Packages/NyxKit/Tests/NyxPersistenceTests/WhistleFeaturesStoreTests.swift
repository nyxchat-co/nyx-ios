import Foundation
import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// `WhistleFeaturesStore` on a real database: the REPLACE of `upsert(_:)`, the foreign key
/// to the thread's conversation, and the stream of one thread's row.
///
/// nyx-android has no `WhistleFeaturesDaoTest`; its DAO is exercised through the whistle
/// repository's fakes there.
@Suite(.timeLimit(.minutes(1)))
struct WhistleFeaturesStoreTests {
  private static let conversationId = "whistle-uuid-1"
  private static let otherConversationId = "whistle-uuid-2"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let store: WhistleFeaturesStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    store = WhistleFeaturesStore(database: database)
  }

  @Test("get returns nothing for a thread without a row")
  func getWithoutARow() async throws {
    try await givenConversations()

    #expect(try await store.get(conversationId: Self.conversationId) == nil)
  }

  @Test("upsert writes the row, then replaces it whole")
  func upsertReplaces() async throws {
    try await givenConversations()

    try await store.upsert(features(Self.conversationId, receive: #"["image"]"#, maxBytes: 1))
    try await store.upsert(
      features(Self.conversationId, supports: false, receive: "[]", maxBytes: 0))
    try await store.upsert(features(Self.otherConversationId, receive: "[]", maxBytes: 2))

    #expect(
      try await store.get(conversationId: Self.conversationId)
        == features(Self.conversationId, supports: false, receive: "[]", maxBytes: 0))
    #expect(try await store.get(conversationId: Self.otherConversationId)?.maxBytes == 2)
  }

  @Test("a write for a thread with no conversation fails with the foreign key error")
  func writesNeedTheConversation() async throws {
    let upsertError = await #expect(throws: DatabaseError.self) {
      try await store.upsert(features(Self.conversationId, maxBytes: 1))
    }

    #expect(upsertError?.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY)

    try await givenConversations()
    #expect(try await store.get(conversationId: Self.conversationId) == nil)
  }

  @Test("observe gives the thread's row now and after each change, nil once it has none")
  func observeFollowsChanges() async throws {
    try await givenConversations()
    var updates = store.observe(conversationId: Self.conversationId).makeAsyncIterator()
    #expect(try await updates.next() == .some(nil))

    try await store.upsert(features(Self.conversationId, maxBytes: 1))
    #expect(try await updates.next() == features(Self.conversationId, maxBytes: 1))

    try await store.upsert(features(Self.conversationId, maxBytes: 2))
    #expect(try await updates.next() == features(Self.conversationId, maxBytes: 2))

    // The conversation's delete cascades to its row
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM conversations WHERE id = ?", arguments: [Self.conversationId])
    }
    #expect(try await updates.next() == .some(nil))
  }

  @Test("observe ends with the error of its query, never with nil")
  func observeFailsWithItsQuery() async throws {
    try await givenConversations()
    try await store.upsert(features(Self.conversationId, maxBytes: 1))
    var updates = store.observe(conversationId: Self.conversationId).makeAsyncIterator()
    #expect(try await updates.next() == features(Self.conversationId, maxBytes: 1))

    // A change the observation sees, after which its query can no longer run
    try await database.write { db in
      try db.execute(sql: "DELETE FROM whistle_features")
      try db.execute(sql: "DROP TABLE whistle_features")
    }

    await #expect(throws: DatabaseError.self) { _ = try await updates.next() }
  }

  private func givenConversations() async throws {
    try await database.write { db in
      try insertConversation(db, id: Self.conversationId)
      try insertConversation(db, id: Self.otherConversationId)
    }
  }

  private func features(
    _ conversationId: String,
    supports: Bool = true,
    receive: String = #"["image"]"#,
    maxBytes: Int64
  ) -> WhistleFeaturesRecord {
    WhistleFeaturesRecord(
      conversationId: conversationId, supportsAttachments: supports, receive: receive,
      maxBytes: maxBytes)
  }
}
