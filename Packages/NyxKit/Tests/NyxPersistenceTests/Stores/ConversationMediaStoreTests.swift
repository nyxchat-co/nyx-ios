import Foundation
import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// nyx-android's `ConversationMediaDaoTest`: the three queries behind a conversation's media screen
///, what each tab lists, in what order, and what no tab lists. Real SQL on a database of its
/// own, since the filters are the point. The test of the exclusion of a message that waits to be
/// sent is left out: this schema has no such status.
@Suite(.timeLimit(.minutes(1)))
struct ConversationMediaStoreTests {
  private static let conversation = "conversation-1"
  private static let other = "conversation-2"
  private static let hidden = "conversation-hidden"
  private static let jpeg = "image/jpeg"
  private static let png = "image/png"
  private static let mp4 = "video/mp4"
  private static let audio = "audio/mp4"
  private static let pdf = "application/pdf"
  private static let now: Int64 = 50_000

  private let storage: StoreDatabase

  init() async throws {
    storage = try StoreDatabase()
    for id in [Self.conversation, Self.other, Self.hidden] {
      try await storage.conversations.insertConversation(
        ConversationRecord(
          id: id, displayName: "Ana", participants: "[]", timestamp: 1_000, type: "DIRECT",
          isHidden: id == Self.hidden))
    }
  }

  private func media(
    limit: Int = 100, in conversationId: String = conversation, now: Int64 = now
  ) async throws -> [String] {
    try await ids(
      storage.attachments.observeMediaItems(
        conversationId: conversationId, now: now, limit: limit))
  }

  private func files(
    limit: Int = 100, in conversationId: String = conversation, now: Int64 = now
  ) async throws -> [String] {
    try await ids(
      storage.attachments.observeFileItems(
        conversationId: conversationId, now: now, limit: limit))
  }

  private func links(
    limit: Int = 100, in conversationId: String = conversation, now: Int64 = now
  ) async throws -> [String] {
    let rows = try await rows(
      storage.attachments.observeLinkMessages(
        conversationId: conversationId, now: now, limit: limit))
    return rows.map(\.id)
  }

  private func ids(_ stream: AsyncThrowingStream<[ConversationItemRow], any Error>) async throws
    -> [String]
  {
    try await rows(stream).map(\.id)
  }

  @Test("should list pictures and videos newest message first, a message's items in item order")
  func listsNewestFirst() async throws {
    try await send("old", timestamp: 1_000, items: [item("old-0", "IMAGE")])
    try await send(
      "new", timestamp: 3_000,
      items: [item("new-0", "VIDEO"), item("new-1", "IMAGE"), item("new-2", "IMAGE")])
    try await send("mid", timestamp: 2_000, items: [item("mid-0", "IMAGE")])

    #expect(try await media() == ["new-0", "new-1", "new-2", "mid-0", "old-0"])
  }

  @Test("should leave voice notes and files out of the media and files out of voice")
  func splitsByKind() async throws {
    try await send(
      "m",
      items: [
        item("image", "IMAGE"), item("video", "VIDEO"),
        item("voice", "VOICE", mediaType: Self.audio),
        item("file", "FILE", mediaType: Self.pdf),
      ])

    #expect(try await media() == ["image", "video"])
    #expect(try await files() == ["file"])
  }

  @Test("should read an unknown kind as a file, as the mapper does")
  func unknownKindIsAFile() async throws {
    try await send("m", items: [item("odd", "HOLOGRAM", mediaType: Self.pdf)])

    #expect(try await files() == ["odd"])
    #expect(try await media().isEmpty)
  }

  @Test(
    "should list a file whose bytes do not fit its claimed kind under files, as the chat draws it")
  func mismatchIsAFile() async throws {
    try await send(
      "m",
      items: [
        item("fake-photo", "IMAGE", sniffedType: "application/zip"),
        item("real-photo", "IMAGE", sniffedType: Self.jpeg),
      ])

    #expect(try await media() == ["real-photo"])
    #expect(try await files() == ["fake-photo"])
  }

  @Test("should split every kind, claimed type and sniffed type the way the chat does")
  func splitsLikeTheChat() async throws {
    let kinds = ["IMAGE", "VIDEO", "VOICE", "FILE"]
    let types = [Self.jpeg, Self.png, Self.mp4, Self.audio, Self.pdf]
    let sniffed: [String?] = [nil] + types.map { Optional($0) } + ["application/zip"]
    var expected: [String: String] = [:]
    var n = 0
    for kind in kinds {
      for type in types {
        for sniff in sniffed {
          let id = "item-\(n)"
          n += 1
          try await send(
            "msg-\(id)", timestamp: 1_000 + Int64(n),
            items: [item(id, kind, mediaType: type, sniffedType: sniff)])
          // The chat shows a mismatch as a file; a voice note that fits is neither media nor a file
          let fits = sniff.map { fitsKind(kind, type, $0) } ?? true
          let shown = fits ? kind : "FILE"
          expected[id] =
            switch shown {
            case "IMAGE", "VIDEO": "media"
            case "FILE": "files"
            default: "none"
            }
        }
      }
    }

    let inMedia = Set(try await media(limit: 1_000))
    let inFiles = Set(try await files(limit: 1_000))

    #expect(inMedia == Set(expected.filter { $0.value == "media" }.keys))
    #expect(inFiles == Set(expected.filter { $0.value == "files" }.keys))
    #expect(!inMedia.isEmpty && !inFiles.isEmpty)
  }

  @Test("should keep an item whose own transfer ran out, with its state, since the tab shows it")
  func keepsLapsedItems() async throws {
    try await send(
      "m",
      items: [item("lapsed", "IMAGE", transferState: "EXPIRED"), item("remote", "IMAGE")])

    let rows = try await rows(
      storage.attachments.observeMediaItems(
        conversationId: Self.conversation, now: Self.now, limit: 100))

    #expect(
      Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.transferState) })
        == ["lapsed": "EXPIRED", "remote": "REMOTE"])
  }

  @Test("should read one conversation only, a hidden one only by its own id")
  func readsOneConversation() async throws {
    try await send(
      "here", items: [item("here-0", "IMAGE"), item("here-f", "FILE", mediaType: Self.pdf)])
    try await send(
      "elsewhere", in: Self.other,
      items: [item("other-0", "IMAGE"), item("other-f", "FILE", mediaType: Self.pdf)])
    try await send(
      "secret", in: Self.hidden,
      items: [item("hidden-0", "IMAGE"), item("hidden-f", "FILE", mediaType: Self.pdf)],
      content: "https://secret.example")

    #expect(try await media() == ["here-0"])
    #expect(try await files() == ["here-f"])
    #expect(try await links().isEmpty)
    #expect(try await media(in: Self.hidden) == ["hidden-0"])
    #expect(try await files(in: Self.hidden) == ["hidden-f"])
    #expect(try await links(in: Self.hidden) == ["secret"])
  }

  @Test("should bound each read by its limit, cutting the newest first")
  func boundsByLimit() async throws {
    for n in 1...5 {
      try await send(
        "m\(n)", timestamp: Int64(n) * 1_000,
        items: [item("i\(n)", "IMAGE"), item("f\(n)", "FILE", mediaType: Self.pdf)],
        content: "see https://example.com/\(n)")
    }

    #expect(try await media(limit: 2) == ["i5", "i4"])
    #expect(try await files(limit: 2) == ["f5", "f4"])
    #expect(try await links(limit: 2) == ["m5", "m4"])
  }

  @Test("should break a tie of timestamps by id, the order the chat has")
  func tiesBreakById() async throws {
    try await send("a", timestamp: 1_000, items: [item("a-0", "IMAGE")])
    try await send("b", timestamp: 1_000, items: [item("b-0", "IMAGE")])

    #expect(try await media() == ["b-0", "a-0"])
  }

  @Test("should hand on the columns a tile needs and leave the keys behind")
  func handsOnTheTileColumns() async throws {
    try await send(
      "m", timestamp: 7_000, status: "DELIVERED", sender: "did:key:zBob",
      items: [
        item(
          "i", "IMAGE", blobId: "BLOB", blobKey: Data(repeating: 1, count: 32),
          digest: Data(repeating: 2, count: 32))
      ])

    let row = try #require(
      try await rows(
        storage.attachments.observeMediaItems(
          conversationId: Self.conversation, now: Self.now, limit: 10)
      ).first)

    #expect(row.messageId == "m")
    #expect(row.senderId == "did:key:zBob")
    #expect(row.messageStatus == "DELIVERED")
    #expect(row.timestamp == 7_000)
    #expect(row.size == 1_000)
    #expect(!row.description.contains("BLOB"))
  }

  @Test("should emit the media again when an item arrives")
  func emitsAgain() async throws {
    try await send("first", timestamp: 1_000, items: [item("first-0", "IMAGE")])
    var iterator = storage.attachments.observeMediaItems(
      conversationId: Self.conversation, now: Self.now, limit: 100
    ).makeAsyncIterator()
    #expect(try await iterator.next()?.map(\.id) == ["first-0"])

    try await send("second", timestamp: 2_000, items: [item("second-0", "IMAGE")])

    #expect(try await next(&iterator) { $0.map(\.id) == ["second-0", "first-0"] } != nil)
  }

  @Test("should list the messages that can hold a link, newest first")
  func listsLinkCandidates() async throws {
    try await send("plain", timestamp: 1_000, content: "no address here")
    try await send("scheme", timestamp: 2_000, content: "look at https://example.com/a")
    try await send("bare", timestamp: 3_000, content: "or example.org")
    try await send(
      "caption", timestamp: 4_000, items: [item("c-0", "IMAGE")], content: "http://localhost/x")

    #expect(try await links() == ["caption", "bare", "scheme"])
  }

  @Test("should leave a system line out of the links")
  func leavesSystemLinesOut() async throws {
    try await send("system", type: "SYSTEM", content: "{\"timer\":\"example.com\"}")
    try await send("fine", content: "https://fine.example")

    #expect(try await links() == ["fine"])
  }

  @Test("should hand on a message's stored preview with its text")
  func handsOnThePreview() async throws {
    let stored = "{\"url\":\"https://example.com/a\",\"title\":\"A\"}"
    try await send("m", content: "https://example.com/a", linkPreview: stored)

    let row = try #require(
      try await rows(
        storage.attachments.observeLinkMessages(
          conversationId: Self.conversation, now: Self.now, limit: 10)
      ).first)

    #expect(row.content == "https://example.com/a")
    #expect(row.linkPreview == stored)
    #expect(!row.description.contains("example.com"))
  }

  @Test("should leave a view-once message out of the three lists, and keep its sibling")
  func leavesViewOnceOut() async throws {
    try await send(
      "once", timestamp: 2_000,
      items: [item("once-0", "IMAGE"), item("once-f", "FILE", mediaType: Self.pdf)],
      content: "https://once.example", viewOnce: true)
    try await send(
      "plain", timestamp: 1_000,
      items: [item("plain-0", "IMAGE"), item("plain-f", "FILE", mediaType: Self.pdf)],
      content: "https://plain.example")

    #expect(try await media() == ["plain-0"])
    #expect(try await files() == ["plain-f"])
    #expect(try await links() == ["plain"])
  }

  @Test("should leave a message deleted for everyone out of the three lists")
  func leavesDeletedOut() async throws {
    try await send(
      "gone", timestamp: 2_000,
      items: [item("gone-0", "IMAGE"), item("gone-f", "FILE", mediaType: Self.pdf)],
      content: "https://gone.example", deletedAt: 3_000)
    try await send(
      "kept", timestamp: 1_000,
      items: [item("kept-0", "IMAGE"), item("kept-f", "FILE", mediaType: Self.pdf)],
      content: "https://kept.example")

    #expect(try await media() == ["kept-0"])
    #expect(try await files() == ["kept-f"])
    #expect(try await links() == ["kept"])
  }

  @Test("should leave a message past its time at now out of the three lists, at its time too")
  func leavesExpiredOut() async throws {
    let late = Self.now + 1
    try await send(
      "past", timestamp: 4_000,
      items: [item("past-0", "IMAGE"), item("past-f", "FILE", mediaType: Self.pdf)],
      content: "https://past.example", expiresAt: Self.now - 1)
    try await send(
      "due", timestamp: 3_000,
      items: [item("due-0", "IMAGE"), item("due-f", "FILE", mediaType: Self.pdf)],
      content: "https://due.example", expiresAt: Self.now)
    try await send(
      "ahead", timestamp: 2_000,
      items: [item("ahead-0", "IMAGE"), item("ahead-f", "FILE", mediaType: Self.pdf)],
      content: "https://ahead.example", expiresAt: late)
    try await send(
      "free", timestamp: 1_000,
      items: [item("free-0", "IMAGE"), item("free-f", "FILE", mediaType: Self.pdf)],
      content: "https://free.example")

    #expect(try await media() == ["ahead-0", "free-0"])
    #expect(try await files() == ["ahead-f", "free-f"])
    #expect(try await links() == ["ahead", "free"])
    // Read again when the time comes, the message that was ahead is out
    #expect(try await media(now: late) == ["free-0"])
    #expect(try await files(now: late) == ["free-f"])
    #expect(try await links(now: late) == ["free"])
  }

  @Test("should hand on a message's time with its item and with its text")
  func handsOnTheTime() async throws {
    try await send(
      "timed", items: [item("timed-0", "IMAGE")], content: "https://timed.example",
      expiresAt: Self.now + 5)

    let item = try #require(
      try await rows(
        storage.attachments.observeMediaItems(
          conversationId: Self.conversation, now: Self.now, limit: 10)
      ).first)
    let link = try #require(
      try await rows(
        storage.attachments.observeLinkMessages(
          conversationId: Self.conversation, now: Self.now, limit: 10)
      ).first)

    #expect(item.expiresAt == Self.now + 5)
    #expect(link.expiresAt == Self.now + 5)
  }

  @Test("should read the items by the conversation's attachment index, in its order, with no sort")
  func itemsUseTheAttachmentIndex() async throws {
    for sql in [AttachmentStore.mediaItemsSql, AttachmentStore.fileItemsSql] {
      let plan = try await plan(of: sql)

      // The attachments of the conversation are the outer loop, so the rows read are theirs
      let outer = try #require(plan.first)
      #expect(
        outer.contains(
          "SEARCH attachments USING INDEX index_attachments_conversation_id_message_timestamp_message_id_item_index"
        ) && outer.contains("conversation_id=?"), "\(plan)")
      #expect(!plan.contains { $0.hasPrefix("SCAN") }, "\(plan)")
      #expect(!plan.contains { $0.contains("messages") && !$0.contains("(id=?)") }, "\(plan)")
      // The index holds the order asked for: nothing is sorted
      #expect(!plan.contains { $0.contains("TEMP B-TREE") }, "\(plan)")
    }
  }

  @Test("should read the messages by the conversation index, in its order, with no sort")
  func linksUseTheMessageIndex() async throws {
    let plan = try await plan(of: AttachmentStore.linkMessagesSql)

    #expect(
      plan.contains {
        $0.contains("index_messages_conversation_id_timestamp_id")
          && $0.contains("conversation_id=?")
      }, "\(plan)")
    #expect(!plan.contains { $0.contains("TEMP B-TREE") }, "\(plan)")
    #expect(!plan.contains { $0.hasPrefix("SCAN") }, "\(plan)")
  }

  @Test("should find the few items of a long conversation, whatever lies between them")
  func findsFewItemsInALongConversation() async throws {
    try await send("old-photo", timestamp: 1, items: [item("old", "IMAGE")])
    try await storage.messages.insertMessages(
      (2...1_001).map { message("t\($0)", timestamp: Int64($0)) })
    try await send(
      "a-file", timestamp: 1_002, items: [item("doc", "FILE", mediaType: Self.pdf)])
    try await storage.messages.insertMessages(
      (1_003...2_002).map { message("t\($0)", timestamp: Int64($0)) })
    try await send("new-photo", timestamp: 2_003, items: [item("new", "IMAGE")])

    #expect(try await media() == ["new", "old"])
    #expect(try await media(limit: 1) == ["new"])
    #expect(try await files() == ["doc"])
  }

  @Test(
    "should list an item under the conversation it was filed in, and under the one its messages move to"
  )
  func movesWithItsMessages() async throws {
    try await send("m", timestamp: 5_000, items: [item("photo", "IMAGE")])
    try await send(
      "elsewhere", in: Self.other, timestamp: 6_000, items: [item("other-photo", "IMAGE")])
    #expect(try await media() == ["photo"])
    #expect(try await media(in: Self.other) == ["other-photo"])

    let moved = try await storage.messages.moveMessagesToConversation(
      fromConversationId: Self.conversation, toConversationId: Self.hidden)

    #expect(moved == 1)
    #expect(try await media().isEmpty)
    #expect(try await media(in: Self.hidden) == ["photo"])
    #expect(try await media(in: Self.other) == ["other-photo"])
  }

  // MARK: - Fixtures

  /// The first list `stream` emits.
  private func rows<Row: Sendable>(_ stream: AsyncThrowingStream<[Row], any Error>) async throws
    -> [Row]
  {
    try #require(try await NyxTestSupport.first(stream))
  }

  /// The plan of `sql` for a conversation and a limit.
  private func plan(of sql: String) async throws -> [String] {
    try await storage.database.read { db in
      try Row.fetchAll(
        db, sql: "EXPLAIN QUERY PLAN \(sql)",
        arguments: ["conversationId": Self.conversation, "now": Self.now, "limit": 10]
      ).map { row -> String in row["detail"] }
    }
  }

  /// `fitsKind` of the data layer's sniffer rule, as the SQL repeats it.
  private func fitsKind(_ kind: String, _ mediaType: String, _ sniffed: String) -> Bool {
    switch kind {
    case "IMAGE": (sniffed == Self.jpeg || sniffed == Self.png) && mediaType == sniffed
    case "VIDEO": sniffed == Self.mp4 && mediaType == Self.mp4
    case "VOICE": (sniffed == Self.mp4 || sniffed == Self.audio) && mediaType == Self.audio
    default: true
    }
  }

  private func message(
    _ id: String, in conversationId: String = Self.conversation, timestamp: Int64 = 1_000,
    status: String = "SENT", sender: String = "did:key:zAna", type: String = "TEXT",
    content: String = "", linkPreview: String? = nil, expiresAt: Int64? = nil,
    viewOnce: Bool = false, deletedAt: Int64? = nil
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: conversationId, senderId: sender, content: content,
      timestamp: timestamp, status: status, type: type, linkPreview: linkPreview,
      expiresAt: expiresAt, viewOnce: viewOnce, deletedAt: deletedAt)
  }

  private func send(
    _ id: String, in conversationId: String = Self.conversation, timestamp: Int64 = 1_000,
    status: String = "SENT", sender: String = "did:key:zAna", type: String = "TEXT",
    items: [AttachmentRecord] = [], content: String = "", linkPreview: String? = nil,
    expiresAt: Int64? = nil, viewOnce: Bool = false, deletedAt: Int64? = nil
  ) async throws {
    try await storage.messages.insertMessage(
      message(
        id, in: conversationId, timestamp: timestamp, status: status, sender: sender,
        type: type, content: content, linkPreview: linkPreview, expiresAt: expiresAt,
        viewOnce: viewOnce, deletedAt: deletedAt))
    guard !items.isEmpty else { return }
    try await storage.attachments.insertAttachments(
      items.enumerated().map { index, item in
        var filed = item
        filed.messageId = id
        filed.conversationId = conversationId
        filed.messageTimestamp = timestamp
        filed.itemIndex = index
        return filed
      })
  }

  private func item(
    _ id: String, _ kind: String, mediaType: String? = nil, sniffedType: String? = nil,
    transferState: String = "REMOTE", blobId: String? = nil, blobKey: Data? = nil,
    digest: Data? = nil
  ) -> AttachmentRecord {
    AttachmentRecord(
      id: id, messageId: "set by send", conversationId: "set by send", messageTimestamp: 0,
      itemIndex: 0, kind: kind, mediaType: mediaType ?? (kind == "VIDEO" ? Self.mp4 : Self.jpeg),
      sniffedType: sniffedType, filename: kind == "FILE" ? "\(id).pdf" : nil, size: 1_000,
      paddedSize: 1_024, blobId: blobId, blobKey: blobKey, digest: digest,
      transferState: transferState)
  }
}
