import NyxDomain
import Testing

@testable import NyxPersistence

/// Queued copies of a message do not outlive it.
@Suite(.timeLimit(.minutes(1)))
struct SyncOutboxPurgeTests {
  private static let chat = "chat"
  private static let device = "device"
  private static let basic = "https://example.org/protocols/basic/1.0/message"
  private static let edit = "https://didcomm.org/navia/1.0/message-edit"
  private static let delete = "https://didcomm.org/navia/1.0/message-delete"
  private static let chatDelete = "https://didcomm.org/navia/1.0/chat-delete"

  let storage: StoreDatabase
  let sync: SyncStore

  init() throws {
    storage = try StoreDatabase()
    sync = SyncStore(database: storage.database)
  }

  private func message(_ id: String) async throws {
    try await storage.messages.insertMessage(
      MessageRecord(
        id: "row-\(id)", wireId: id, conversationId: Self.chat, senderId: "us", content: id,
        timestamp: 1_000, status: "SENT", type: "TEXT"))
  }

  private func queue(_ kind: String, _ body: String, at: Int64 = 1_000) async throws {
    try await sync.enqueue(
      deviceId: Self.device, kind: kind, conversationId: Self.chat, body: body, now: at,
      replacing: false)
  }

  /// A `sent` item of the inner message `id` of `type` with `body`.
  private func sent(_ id: String, _ type: String, body: String = "text", at: Int64 = 1_000)
    async throws
  {
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"\#(id)","type":"\#(type)","body":"\#(body)"}}"#,
      at: at)
  }

  /// The inner ids and kinds still queued.
  private func left() async throws -> [String] {
    try await sync.pending(deviceId: Self.device).map { row in
      guard let start = row.body.range(of: #""id":""#) else { return row.kind }
      return String(row.body[start.upperBound...].prefix { $0 != "\"" })
    }
  }

  private func start() async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.chat, displayName: "Chat", participants: "[]", timestamp: 1_000,
        type: "DIRECT", status: "ACTIVE"))
    try await message("one")
    try await message("two")
    try await sent("one", Self.basic)
    try await sent("edit-one", Self.edit, body: #"{\"id\":\"one\"}"#)
    try await sent("delete-one", Self.delete, body: #"{\"ids\":[\"one\"]}"#)
    try await sent("delete-chat", Self.chatDelete, body: "{}")
    try await sent("two", Self.basic)
  }

  enum Removal: CaseIterable {
    case erased, removed, cleared, autoDeleted
  }

  @Test(
    "a message that goes takes its queued copies along, no delete", arguments: Removal.allCases)
  func messageGoes(_ removal: Removal) async throws {
    try await start()

    switch removal {
    case .erased: _ = try await storage.messages.markErased(messageId: "row-one", deletedAt: 2_000)
    case .removed: _ = try await storage.messages.deleteMessageById("row-one")
    case .cleared:
      _ = try await storage.messages.deleteClearableMessages(Self.chat, now: 2_000)
    case .autoDeleted:
      _ = try await storage.messages.deleteAutoDeletableMessages(before: 2_000, now: 2_000)
    }

    let both = removal == .cleared || removal == .autoDeleted
    let deletes = ["delete-one", "delete-chat"]
    #expect(try await left() == (both ? deletes : deletes + ["two"]))
  }

  @Test("a deleted chat takes its queued copies, and leaves its deletes and its state")
  func chatGoes() async throws {
    try await start()
    try await queue("read", #"{"t":"read","conv":"chat","until":1}"#)
    try await queue("conv", #"{"t":"conv","conv":"chat","rev":1,"blocked":true}"#)
    try await queue("local-delete", #"{"t":"local-delete","conv":"chat"}"#)

    try await storage.messages.deleteMessagesForConversation(Self.chat)

    #expect(try await left() == ["delete-one", "delete-chat", "read", "conv", "local-delete"])
  }

  @Test("the copies of several messages go in one call")
  func batch() async throws {
    try await start()

    try await storage.messages.purgeQueuedCopies(messageIds: ["row-one", "row-two"])

    #expect(try await left() == ["delete-one", "delete-chat"])
  }

  @Test(
    "a queued edit takes the old text out of what waits for the device",
    arguments: [
      (basic, #""before""#),
      (
        "https://didcomm.org/navia-media/1.0/attachment",
        #"{"text":"before","link_preview":{"url":"u"},"timer":{"secs":5}}"#
      ),
    ])
  func editReplacesTheText(type: String, body: String) async throws {
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"one","type":"\#(type)","body":\#(body)}}"#
    )
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"e1","type":"\#(Self.edit)","body":{"id":"one","at":1,"text":"between"}}}"#
    )
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"e2","type":"\#(Self.edit)","body":{"id":"one","at":2,"text":"after"}}}"#
    )

    let rows = try await sync.pending(deviceId: Self.device)
    #expect(try await left() == ["one", "e2"])
    #expect(rows.allSatisfy { !$0.body.contains("before") && !$0.body.contains("between") })
    #expect(rows.first?.body.contains("after") == true)
    #expect(rows.first?.body.contains("link_preview") == false)
  }

  @Test("how a gone chat stands and was read is dropped after 30 days, a standing one's is kept")
  func staleStateOfAGoneChat() async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.chat, displayName: "Chat", participants: "[]", timestamp: 1_000,
        type: "DIRECT", status: "ACTIVE"))
    try await queue("read", #"{"t":"read","conv":"chat","until":1}"#)
    try await sync.enqueue(
      deviceId: Self.device, kind: "conv", conversationId: "gone",
      body: #"{"t":"conv","conv":"gone","rev":1}"#, now: 1_000, replacing: false)

    try await storage.database.write { db in
      try SyncOutboxPurge.copies(queuedBefore: 2_000, db)
    }

    #expect(try await sync.pending(deviceId: Self.device).map(\.kind) == ["read"])
  }

  @Test("a copy queued for more than 30 days is dropped, and no delete")
  func stale() async throws {
    let now = SyncOutboxPurge.maxAgeMs + 10_000
    try await sent("old", Self.basic, at: 9_999)
    try await sent("delete", Self.delete, at: 9_999)
    try await queue("local-delete", #"{"t":"local-delete","conv":"chat"}"#, at: 9_999)
    try await sent("young", Self.basic, at: 10_000)

    try await sync.dropStaleCopies(now: now)

    #expect(try await left() == ["delete", "young"])
  }
}
