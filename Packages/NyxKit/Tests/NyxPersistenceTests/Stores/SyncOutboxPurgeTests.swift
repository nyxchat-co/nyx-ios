import GRDB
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
  private static let reaction = "https://didcomm.org/navia/1.0/reaction"
  private static let chatDelete = "https://didcomm.org/navia/1.0/chat-delete"

  let storage: StoreDatabase
  let sync: SyncStore

  init() throws {
    storage = try StoreDatabase()
    sync = SyncStore(database: storage.database)
  }

  private func message(_ id: String, from author: String) async throws {
    try await storage.messages.insertMessage(
      MessageRecord(
        id: "row-\(id)", wireId: id, conversationId: Self.chat, senderId: author, content: id,
        timestamp: 1_000, status: "SENT", type: "TEXT"))
  }

  private func queue(_ kind: String, _ body: String, at: Int64 = 1_000) async throws {
    try await sync.enqueue(
      deviceId: Self.device, kind: kind, conversationId: Self.chat, body: body, now: at,
      replacing: false)
  }

  /// A `sent` item, or one of `kind`, of the inner message `id` of `type` with `body`.
  private func sent(
    _ id: String, _ type: String, body: String = "text", at: Int64 = 1_000, kind: String = "sent"
  ) async throws {
    try await queue(
      kind,
      #"{"t":"\#(kind)","conv":"chat","from":"\#(Self.author(kind))","inner":"#
        + #"{"id":"\#(id)","type":"\#(type)","body":"\#(body)"}}"#,
      at: at)
  }

  /// The inner ids and kinds still queued.
  private func left() async throws -> [String] {
    try await sync.pending(deviceId: Self.device).map { row in
      guard let start = row.body.range(of: #""id":""#) else { return row.kind }
      return String(row.body[start.upperBound...].prefix { $0 != "\"" })
    }
  }

  /// Who wrote the messages of an item of `kind`: ours are sent, a peer's are received.
  private static func author(_ kind: String) -> String { kind == "recv" ? "peer" : "us" }

  private static let participants =
    #"[{"userId":"us","displayName":"Me","role":"MEMBER","isCurrentUser":true,"joinedAt":1},"#
    + #"{"userId":"peer","displayName":"Bo","role":"MEMBER","isCurrentUser":false,"joinedAt":1}]"#

  private func start(_ kind: String = "sent") async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.chat, displayName: "Chat", participants: Self.participants, timestamp: 1_000,
        type: "DIRECT", status: "ACTIVE"))
    try await message("one", from: Self.author(kind))
    try await message("two", from: Self.author(kind))
    try await sent("one", Self.basic, kind: kind)
    try await sent("edit-one", Self.edit, body: #"{\"id\":\"one\"}"#, kind: kind)
    try await sent("delete-one", Self.delete, body: #"{\"ids\":[\"one\"]}"#, kind: kind)
    try await sent("delete-chat", Self.chatDelete, body: "{}", kind: kind)
    try await sent("two", Self.basic, kind: kind)
  }

  enum Removal: CaseIterable {
    case erased, removed, cleared, autoDeleted
  }

  @Test(
    "a message that goes takes its queued copies along, no delete", arguments: Removal.allCases,
    ["sent", "recv"])
  func messageGoes(_ removal: Removal, _ kind: String) async throws {
    try await start(kind)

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

  @Test(
    "a deleted chat takes its queued copies and a peer's deletes, and leaves ours and its state",
    arguments: ["sent", "recv"])
  func chatGoes(_ kind: String) async throws {
    try await start(kind)
    try await queue("read", #"{"t":"read","conv":"chat","until":1}"#)
    try await queue("conv", #"{"t":"conv","conv":"chat","rev":1,"blocked":true}"#)
    try await queue("local-delete", #"{"t":"local-delete","conv":"chat"}"#)

    try await storage.messages.deleteMessagesForConversation(Self.chat)

    let ours = kind == "sent" ? ["delete-one", "delete-chat"] : []
    #expect(try await left() == ours + ["read", "conv", "local-delete"])
  }

  @Test("the copies of several messages go in one call")
  func batch() async throws {
    try await start()

    try await storage.messages.purgeQueuedCopies(messageIds: ["row-one", "row-two"])

    #expect(try await left() == ["delete-one", "delete-chat"])
  }

  /// A chat with `us` and `peer`, a message of each, and both queued for the other device.
  private func startEdited() async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.chat, displayName: "Chat", participants: Self.participants, timestamp: 1_000,
        type: "DIRECT", status: "ACTIVE"))
    // Ours travels under its local id; the peer's has one of the sender's choice, here ours too
    try await storage.messages.insertMessage(
      MessageRecord(
        id: "one", wireId: "one", conversationId: Self.chat, senderId: "us", content: "before",
        timestamp: 1_000, status: "SENT", type: "TEXT"))
    try await storage.messages.insertMessage(
      MessageRecord(
        id: "row-theirs", wireId: "one", conversationId: Self.chat, senderId: "peer",
        content: "theirs", timestamp: 1_000, status: "DELIVERED", type: "TEXT"))
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"one","type":"\#(Self.basic)","body":"before"}}"#)
    try await queue(
      "recv",
      #"{"t":"recv","conv":"chat","from":"peer","inner":{"id":"one","type":"\#(Self.basic)","body":"theirs"}}"#
    )
  }

  private func bodies() async throws -> [String] {
    try await sync.pending(deviceId: Self.device).map(\.body)
  }

  /// The two messages of `startEdited`, each with the other's reaction: a reaction to another's
  /// message names its author.
  private func startReacted() async throws {
    try await startEdited()
    try await queue(
      "recv",
      #"{"t":"recv","conv":"chat","from":"peer","inner":{"id":"their-reaction","#
        + #""type":"\#(Self.reaction)","body":"{\"id\":\"one\",\"from\":\"us\"}"}}"#)
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"our-reaction","#
        + #""type":"\#(Self.reaction)","body":"{\"id\":\"one\",\"from\":\"peer\"}"}}"#)
  }

  @Test(
    "a removed message takes no queued copy of another author's message under the same id",
    arguments: [("one", ["one", "our-reaction"]), ("row-theirs", ["one", "their-reaction"])])
  func removedTakesItsAuthorsAlone(removed: String, stays: [String]) async throws {
    try await startReacted()

    _ = try await storage.messages.deleteMessageById(removed)

    #expect(try await left() == stays)
  }

  @Test("a view once that is used up drops the copy of that message alone")
  func viewOnceDropsItsCopyAlone() async throws {
    try await startReacted()

    try await storage.messages.purgeQueuedCopy(ofViewOnce: "one")

    #expect(try await left() == ["one", "their-reaction", "our-reaction"])
    #expect(try await bodies()[0].contains("theirs"))
  }

  @Test("an edit that is only queued changes nothing of what waits")
  func queuedEditRewritesNothing() async throws {
    try await startEdited()

    // As a frame relayed from a sender with an old list, before anything has checked its author
    try await queue(
      "recv",
      #"{"t":"recv","conv":"chat","from":"peer","inner":{"id":"e1","type":"\#(Self.edit)","body":"{\"id\":\"one\",\"at\":2,\"text\":\"forged\"}"}}"#
    )

    let rows = try await bodies()
    #expect(rows.count == 3)
    #expect(rows.first?.contains(#""body":"before""#) == true)
  }

  @Test("an accepted edit takes the old text of its author's message out of what waits")
  func acceptedEditRewrites() async throws {
    try await startEdited()
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"e1","type":"\#(Self.edit)","body":"{\"id\":\"one\",\"at\":1,\"text\":\"between\"}"}}"#
    )

    _ = try await storage.messages.applyEdit(
      messageId: "one", text: "after", linkPreview: nil, at: 2)

    let rows = try await bodies()
    #expect(rows.count == 2)
    #expect(rows.first?.contains(#""body":"after""#) == true)
    #expect(!rows.contains { $0.contains("before") || $0.contains("between") })
    #expect(rows.last?.contains(#""body":"theirs""#) == true)
  }

  @Test("another sender's message under the same id keeps its own edit to itself")
  func editOfTheSameIdByAnother() async throws {
    try await startEdited()

    _ = try await storage.messages.applyEdit(
      messageId: "row-theirs", text: "forged", linkPreview: nil, at: 2)

    let rows = try await bodies()
    #expect(rows.first?.contains(#""body":"before""#) == true)
    #expect(rows.last?.contains(#""body":"forged""#) == true)
  }

  @Test("an edited message keeps the reply and the timer it waits with")
  func editKeepsTheRestOfTheBody() async throws {
    try await startEdited()
    try await storage.database.write { db in
      try db.execute(sql: "DELETE FROM sync_outbox")
    }
    try await queue(
      "sent",
      #"{"t":"sent","conv":"chat","inner":{"id":"one","type":"\#(Self.basic)","body":"{\"text\":\"before\",\"timer\":{\"secs\":5,\"rev\":1},\"link_preview\":{\"url\":\"u\"}}"}}"#
    )

    _ = try await storage.messages.applyEdit(
      messageId: "one", text: "after", linkPreview: nil, at: 2)

    let row = try await bodies().first ?? ""
    #expect(row.contains("after") && !row.contains("before"))
    #expect(row.contains("timer") && !row.contains("link_preview"))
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
