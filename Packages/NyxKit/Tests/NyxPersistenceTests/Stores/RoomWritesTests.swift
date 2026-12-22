import GRDB
import Testing

@testable import NyxPersistence

/// The writes of `RoomWrites` and `SQLListParameter`, Room's generated `@Insert(IGNORE)`,
/// `@Upsert`, `@Update` and list parameters, on the real schema.
@Suite(.timeLimit(.minutes(1)))
struct RoomWritesTests {
  private let storage: StoreDatabase

  init() throws {
    storage = try StoreDatabase()
  }

  private func contacts() async throws -> [ContactRecord] {
    try await storage.database.read { db in
      try ContactRecord.fetchAll(db, sql: "SELECT * FROM contacts ORDER BY id")
    }
  }

  @Test(
    "insertOrIgnore returns the new row id, or -1 when the primary key or a unique index refuses")
  func insertOrIgnore() async throws {
    let ids = try await storage.database.write { db in
      [
        try ContactRecord(id: "a", displayName: "Ana", did: "did:a").insertOrIgnore(db),
        try ContactRecord(id: "b", displayName: "Bob", did: "did:b").insertOrIgnore(db),
        try ContactRecord(id: "a", displayName: "Other", did: "did:c").insertOrIgnore(db),
        try ContactRecord(id: "c", displayName: "Other", did: "did:a").insertOrIgnore(db),
      ]
    }

    #expect(ids == [1, 2, -1, -1])
    #expect(try await contacts().map(\.displayName) == ["Ana", "Bob"])
  }

  @Test("upsertRow inserts, updates the row with the same key in place, and throws other failures")
  func upsertRow() async throws {
    try await storage.database.write { db in
      try insertConversation(db, id: "conversation-1")
      try insertMessage(db, id: "message-1", conversationId: "conversation-1")
      try AttachmentRecord(
        id: "att-0", messageId: "message-1", conversationId: "conversation-1",
        messageTimestamp: 1_000, itemIndex: 0, kind: "IMAGE",
        mediaType: "image/jpeg", size: 1, paddedSize: 1, transferState: "REMOTE"
      ).insert(db)
    }
    let message = MessageRecord(
      id: "message-1", wireId: "message-1", conversationId: "conversation-1",
      senderId: "did:key:zAna",
      content: "edited", timestamp: 2, status: "READ", type: "TEXT")

    try await storage.database.write { db in try message.upsertRow(db) }
    let failure = await thrownError {
      try await storage.database.write { db in
        var orphan = message
        orphan.id = "message-2"
        orphan.wireId = "message-2"
        orphan.conversationId = "missing"
        try orphan.upsertRow(db)
      }
    }

    #expect(try await storage.messages.getMessageById("message-1") == message)
    #expect(try await storage.attachments.getAttachment("att-0") != nil)
    #expect(extendedCode(failure) == .SQLITE_CONSTRAINT_FOREIGNKEY)
  }

  @Test("upsertRow on a unique index other than the key updates by the key, as Room's does")
  func upsertRowOnAnotherUniqueIndex() async throws {
    try await storage.database.write { db in
      try ContactRecord(id: "a", displayName: "Ana", did: "did:a").insert(db)
      try ContactRecord(id: "b", displayName: "Bob", did: "did:b").insert(db)
      // The DID is taken by "a"; the update by the key then moves "b" onto it, which fails too
      try? ContactRecord(id: "b", displayName: "Bob 2", did: "did:a").upsertRow(db)
      // The DID is taken, and no row has the key: the update changes nothing
      try ContactRecord(id: "c", displayName: "Cy", did: "did:a").upsertRow(db)
    }

    #expect(
      try await contacts() == [
        ContactRecord(id: "a", displayName: "Ana", did: "did:a"),
        ContactRecord(id: "b", displayName: "Bob", did: "did:b"),
      ])
  }

  @Test("updateRow returns the rows it changed, 0 for a row that is not there")
  func updateRow() async throws {
    let counts = try await storage.database.write { db in
      try ContactRecord(id: "a", displayName: "Ana", did: "did:a").insert(db)
      return [
        try ContactRecord(id: "a", displayName: "Ana 2", did: "did:a").updateRow(db),
        try ContactRecord(id: "missing", displayName: "X", did: "did:x").updateRow(db),
      ]
    }

    #expect(counts == [1, 0])
    #expect(try await contacts().map(\.displayName) == ["Ana 2"])
  }

  @Test("a list parameter gives a placeholder per value, and an empty list an empty set")
  func listParameter() async throws {
    let list = SQLListParameter("ids", ["a", "c", "a"])
    let empty = SQLListParameter("ids", [])
    try await storage.database.write { db in
      for id in ["a", "b", "c"] {
        try ContactRecord(id: id, displayName: id, did: "did:\(id)").insert(db)
      }
    }

    let (matched, none, notIn) = try await storage.database.read { db in
      (
        try String.fetchAll(
          db, sql: "SELECT id FROM contacts WHERE id IN (\(list.placeholders)) ORDER BY id",
          arguments: list.arguments),
        try String.fetchAll(
          db, sql: "SELECT id FROM contacts WHERE id IN (\(empty.placeholders))",
          arguments: empty.arguments),
        try String.fetchAll(
          db,
          sql: "SELECT id FROM contacts WHERE id NOT IN (\(list.placeholders)) AND id != :other",
          arguments: ["other": "z"] &+ list.arguments)
      )
    }

    #expect(list.placeholders == ":ids0, :ids1, :ids2")
    #expect(empty.placeholders == "")
    #expect(matched == ["a", "c"])
    #expect(none.isEmpty)
    #expect(notIn == ["b"])
  }
}
