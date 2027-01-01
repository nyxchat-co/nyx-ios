import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `MessageLifetimeRepositoryImpl` over a real database: nyx-android's
/// `MessageLifetimeRepositoryImplTest`. The sweep removes due rows with their tombstone, quotes and
/// files; a view-once item is opened once and consumed to an "Opened" line.
@Suite(.timeLimit(.minutes(1)))
struct MessageLifetimeRepositoryImplTests {
  private static let chat = "chat-1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let now: Int64 = 1_700_000_000_000

  private let db: TestDatabase
  private let clock = ManualClock(wallMillis: MessageLifetimeRepositoryImplTests.now)
  private let effects = Effects()
  private let inFlight = SendsInFlight()
  private let repository: MessageLifetimeRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    let effects = effects
    let logSink = RecordingLogSink()
    repository = MessageLifetimeRepositoryImpl(
      messageStore: db.messages, attachmentStore: db.attachments,
      transaction: GRDBTransactionRunner(database: db.database),
      control: MessageControlRepositoryImpl(
        messageStore: db.messages, conversationStore: db.conversations,
        groupPendingFrameStore: GroupPendingFrameStore(database: db.database),
        contactStore: db.contacts, groupMemberStore: db.groupMembers,
        transaction: GRDBTransactionRunner(database: db.database), clock: clock),
      clock: clock,
      deleteFiles: { effects.record(files: $0) },
      clearDecrypted: { effects.recordClear() },
      removePacked: { effects.record(packed: $0) },
      inFlight: inFlight,
      log: logSink.log(.persistence))
    try await db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], unreadCount: 2, timestamp: 1_000))
  }

  private func received(
    _ id: String, wireId: String? = nil, expiresAt: Int64? = nil, viewOnce: Bool = false,
    viewedAt: Int64? = nil, replyTo: String? = nil, replyQuote: String? = nil,
    status: String = "READ"
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: wireId ?? "wire-\(id)", conversationId: Self.chat, senderId: Self.peer,
      content: "hi", timestamp: 1_000, status: status, type: "TEXT", replyToMessageId: replyTo,
      replyQuote: replyQuote, expiresAt: expiresAt, viewOnce: viewOnce, viewedAt: viewedAt)
  }

  private func own(_ id: String, expiresAt: Int64?) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: Self.chat, senderId: Self.ours, content: "mine",
      timestamp: 1_000, status: "SENT", type: "TEXT", expiresAt: expiresAt)
  }

  private func item(_ id: String, message: String, state: String, file: String?)
    -> AttachmentRecord
  {
    AttachmentRecord(
      id: id, messageId: message, conversationId: Self.chat, messageTimestamp: 1_000, itemIndex: 0,
      kind: "IMAGE", mediaType: "image/jpeg", size: 10, paddedSize: 16, localFile: file,
      transferState: state)
  }

  // MARK: Expiry

  @Test("a due received message goes with a tombstone, and a due own message without one")
  func dueMessagesGo() async throws {
    try await db.messages.insertNewMessage(received("r1", expiresAt: Self.now - 1))
    try await db.messages.insertNewMessage(own("o1", expiresAt: Self.now - 1))
    try await db.messages.insertNewMessage(received("later", expiresAt: Self.now + 5_000))

    let result = try await repository.expireDue()

    #expect(result == ExpiryResult(expired: 2, heldBack: 0))
    #expect(try await db.messages.getMessageById("r1") == nil)
    #expect(try await db.messages.getMessageById("o1") == nil)
    #expect(try await db.messages.getMessageById("later") != nil)
    #expect(
      try await db.messages.isTombstoned(senderDid: Self.peer, wireId: "wire-r1", now: Self.now))
    #expect(try await !db.messages.isTombstoned(senderDid: Self.ours, wireId: "o1", now: Self.now))
  }

  @Test("a message that expires takes the copy that waits for our other device along")
  func expiryTakesTheQueuedCopy() async throws {
    try await db.messages.insertNewMessage(received("r1", expiresAt: Self.now - 1))
    let sync = SyncStore(database: db.database)
    try await sync.enqueue(
      deviceId: "device", kind: "recv", conversationId: Self.chat,
      body:
        #"{"t":"recv","conv":"chat-1","from":"did:peer:2.EzPeer","inner":{"id":"wire-r1","type":"t","body":"hi"}}"#,
      now: 1_000, replacing: false)

    _ = try await repository.expireDue()

    #expect(try await sync.pending(deviceId: "device").isEmpty)
  }

  /// A message filed with a lifetime of a minute.
  private func timed(
    _ id: String, in chat: String = MessageLifetimeRepositoryImplTests.chat,
    status: String = "SENT",
    at: Int64 = MessageLifetimeRepositoryImplTests.now - 10_000, expiresAt: Int64? = nil,
    fromSync: Bool = true
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: "wire-\(id)", conversationId: chat, senderId: Self.ours, content: "mine",
      timestamp: at, status: status, type: "TEXT", ttlSecs: 60, expiresAt: expiresAt,
      fromSync: fromSync)
  }

  @Test("a clock that is missing on a message our other device sent starts from its send")
  func startsMissingClocks() async throws {
    try await db.insert(
      conversationRecord(id: "note", type: .noteToSelf, participants: []),
      conversationRecord(id: "org", type: .whistle, participants: []))
    let rows = [
      timed("sent"), timed("delivered", status: "DELIVERED"), timed("read", status: "READ"),
      timed("ahead", at: Self.now + 3_600_000), timed("running", expiresAt: Self.now + 5),
      timed("waiting", status: "SENDING"), timed("failed", status: "FAILED"),
      timed("scheduled", status: "SCHEDULED"),
      timed("unread", status: "DELIVERED", fromSync: false),
      timed("note-row", in: "note"), timed("org-row", in: "org"),
    ]
    for row in rows { try await db.messages.insertNewMessage(row) }

    try await repository.startMissingClocks()

    var clocks: [String: Int64] = [:]
    for row in rows {
      clocks[row.id] = try await db.messages.getMessageById(row.id)?.expiresAt
    }
    #expect(
      clocks == [
        "sent": Self.now + 50_000, "delivered": Self.now + 50_000, "read": Self.now + 50_000,
        "ahead": Self.now + 60_000, "running": Self.now + 5,
      ])
  }

  @Test("the sweep takes an overdue one and its files once its clock has started")
  func sweepsAStartedClock() async throws {
    try await db.messages.insertNewMessage(timed("old", at: Self.now - 120_000))
    try await db.attachments.insertAttachments([
      item("a1", message: "old", state: "AVAILABLE", file: "a1.bin")
    ])

    try await repository.startMissingClocks()
    let result = try await repository.expireDue()

    #expect(result == ExpiryResult(expired: 1, heldBack: 0))
    #expect(effects.files == ["a1.bin"])
  }

  @Test("the tombstone of an expired message gates for 35 days")
  func tombstoneRetention() async throws {
    try await db.messages.insertNewMessage(received("r1", expiresAt: Self.now - 1))

    _ = try await repository.expireDue()

    let day: Int64 = 24 * 60 * 60 * 1_000
    #expect(
      try await db.messages.isTombstoned(
        senderDid: Self.peer, wireId: "wire-r1", now: Self.now + 34 * day))
    #expect(
      try await !db.messages.isTombstoned(
        senderDid: Self.peer, wireId: "wire-r1", now: Self.now + 36 * day))
  }

  @Test("the snippet of a quote of an expired message is blanked, and the quote stays")
  func quoteIsBlanked() async throws {
    try await db.messages.insertNewMessage(received("r1", expiresAt: Self.now - 1))
    let quote = ReplyToCodec.encode(
      ReplyTo(id: "wire-r1", senderId: Self.peer, kind: .text, text: "secret"))
    try await db.messages.insertNewMessage(
      own("reply", expiresAt: nil).with(replyTo: "wire-r1", replyQuote: quote))

    _ = try await repository.expireDue()

    let row = try await db.messages.getMessageById("reply")
    let decoded = ReplyToCodec.decode(row?.replyQuote)
    #expect(decoded?.id == "wire-r1")
    #expect(decoded?.text == nil)
  }

  @Test("the files of the items go after the commit, with the decrypted copies and the packed copy")
  func filesAndCopiesGo() async throws {
    try await db.messages.insertNewMessage(received("r1", expiresAt: Self.now - 1))
    try await db.attachments.insertAttachments([
      item("a1", message: "r1", state: "DOWNLOADED", file: "file-a1.bin")
    ])

    _ = try await repository.expireDue()

    #expect(effects.files == ["file-a1.bin"])
    #expect(effects.clears == 1)
    #expect(effects.packed == ["r1"])
    #expect(try await db.attachments.getAttachmentsForMessage("r1").isEmpty)
  }

  @Test("nothing of an expired message is left to find: no preview, no thumb, no search, no media")
  func nothingLeftToFind() async throws {
    var timed = received("r1", expiresAt: Self.now - 1)
    timed.content = "findable needle"
    try await db.messages.insertNewMessage(timed)
    try await db.messages.insertThumb(LinkPreviewThumbRecord(messageId: "r1", thumb: Data([1])))
    try await db.attachments.insertAttachments([
      item("a1", message: "r1", state: "DOWNLOADED", file: "file-a1.bin")
    ])
    try await db.attachments.insertPreview(
      AttachmentPreviewRecord(attachmentId: "a1", thumb: Data([2])))
    // Search hides a message once its time has passed by the wall clock, which these fixtures are
    // long past; the media list is read at the fixed time, so it still lists the item
    #expect(try await db.messages.searchMessages("needle").isEmpty)
    #expect(
      try await firstValue(
        of: db.attachments.observeMediaItems(
          conversationId: Self.chat, now: Self.now - 2, limit: 10)
      ).count == 1)
    #expect(
      try await firstValue(
        of: db.attachments.observeMediaItems(conversationId: Self.chat, now: Self.now, limit: 10)
      ).isEmpty)

    _ = try await repository.expireDue()

    #expect(try await db.messages.searchMessages("needle").isEmpty)
    #expect(
      try await firstValue(
        of: db.attachments.observeMediaItems(
          conversationId: Self.chat, now: Self.now - 2, limit: 10)
      ).isEmpty)
    #expect(try await db.attachments.getPreview("a1") == nil)
    #expect(try await db.messages.thumbOf(messageId: "r1") == nil)
    #expect(effects.files == ["file-a1.bin"])
  }

  @Test("a message with an item in transfer is held back and counted")
  func heldBack() async throws {
    try await db.messages.insertNewMessage(received("r1", expiresAt: Self.now - 1))
    try await db.attachments.insertAttachments([
      item("a1", message: "r1", state: "DOWNLOADING", file: nil)
    ])

    let result = try await repository.expireDue()

    #expect(result == ExpiryResult(expired: 0, heldBack: 1))
    #expect(try await db.messages.getMessageById("r1") != nil)
  }

  @Test("a waiting row a send attempt holds is left when it is given up, and taken after")
  func rowOfASendInFlightIsLeft() async throws {
    let day: Int64 = 24 * 60 * 60 * 1_000
    try await db.messages.insertNewMessage(
      MessageRecord(
        id: "wait", wireId: "wait", conversationId: Self.chat, senderId: Self.ours,
        content: "mine", timestamp: 1_000, status: "SENDING", type: "TEXT", ttlSecs: 60,
        expiresAt: Self.now - 30 * day))
    _ = inFlight.enter("wait")

    let held = try await repository.expireDue()

    #expect(held == ExpiryResult(expired: 0, heldBack: 1))
    #expect(try await db.messages.getMessageById("wait") != nil)
    inFlight.leave("wait")
    #expect(try await repository.expireDue().expired == 1)
  }

  @Test("more due rows than one batch are all removed")
  func moreThanOneBatch() async throws {
    let count = MessageLifetimeRepositoryImpl.batch + 7
    try await db.messages.insertMessages(
      (0..<count).map { received("r\($0)", expiresAt: Self.now - 1) })

    let result = try await repository.expireDue()

    #expect(result.expired == count)
    #expect(try await db.messages.getDueMessages(now: Self.now, limit: 1).isEmpty)
  }

  @Test("the unread count never stays above the unread messages left")
  func unreadIsClamped() async throws {
    try await db.messages.insertNewMessage(
      received("r1", expiresAt: Self.now - 1, status: "DELIVERED"))
    try await db.messages.insertNewMessage(received("r2", status: "DELIVERED"))

    _ = try await repository.expireDue()

    #expect(try await db.conversations.getConversationById(Self.chat)?.unreadCount == 1)
  }

  // MARK: View once

  @Test("the first open of a received view-once message is granted, and every later one refused")
  func openOnce() async throws {
    try await db.messages.insertNewMessage(received("v1", viewOnce: true))

    #expect(try await repository.openViewOnce(messageId: "v1") == .opened)
    #expect(try await repository.openViewOnce(messageId: "v1") == .refused)
    #expect(try await db.messages.getMessageById("v1")?.viewedAt == Self.now)
  }

  @Test("an open is refused for a message that is our own, not view-once, or gone")
  func openRefused() async throws {
    try await db.messages.insertNewMessage(received("plain"))
    try await db.messages.insertNewMessage(
      own("mine", expiresAt: nil).with(viewOnce: true))

    #expect(try await repository.openViewOnce(messageId: "plain") == .refused)
    #expect(try await repository.openViewOnce(messageId: "mine") == .refused)
    #expect(try await repository.openViewOnce(messageId: "gone") == .refused)
  }

  @Test("consuming deletes the items and their files and keeps the row as the Opened line")
  func consume() async throws {
    try await db.messages.insertNewMessage(received("v1", viewOnce: true, viewedAt: 5))
    let sync = SyncStore(database: db.database)
    try await sync.enqueue(
      deviceId: "device", kind: "recv", conversationId: Self.chat,
      body:
        #"{"t":"recv","conv":"chat-1","from":"did:peer:2.EzPeer","inner":{"id":"wire-v1","type":"t","body":"hi"}}"#,
      now: 1_000, replacing: false)
    try await db.attachments.insertAttachments([
      item("a1", message: "v1", state: "DOWNLOADED", file: "file-v1.bin")
    ])

    try await repository.consumeViewOnce(messageId: "v1")

    #expect(try await db.attachments.getAttachmentsForMessage("v1").isEmpty)
    let row = try await db.messages.getMessageById("v1")
    #expect(row != nil)
    #expect(row?.content == "")
    #expect(effects.files == ["file-v1.bin"])
    #expect(effects.clears == 1)
    #expect(try await sync.pending(deviceId: "device").isEmpty)
  }

  @Test("the backlog consumes an opened look that was never closed, and leaves the one in view")
  func backlog() async throws {
    try await db.messages.insertNewMessage(received("v1", viewOnce: true))
    try await db.messages.insertNewMessage(received("v2", viewOnce: true, viewedAt: 5))
    try await db.attachments.insertAttachments([
      item("a1", message: "v1", state: "DOWNLOADED", file: "file-v1.bin"),
      item("a2", message: "v2", state: "DOWNLOADED", file: "file-v2.bin"),
    ])
    // v1 is open in the viewer of this process, v2 was opened by a process that died
    #expect(try await repository.openViewOnce(messageId: "v1") == .opened)

    #expect(try await repository.consumeViewOnceBacklog() == 1)

    #expect(try await db.attachments.getAttachmentsForMessage("v1").count == 1)
    #expect(try await db.attachments.getAttachmentsForMessage("v2").isEmpty)

    try await repository.consumeViewOnce(messageId: "v1")
    #expect(try await repository.consumeViewOnceBacklog() == 0)
  }
}

extension MessageRecord {
  fileprivate func with(
    replyTo: String? = nil, replyQuote: String? = nil, viewOnce: Bool? = nil
  ) -> MessageRecord {
    var copy = self
    if let replyTo { copy.replyToMessageId = replyTo }
    if let replyQuote { copy.replyQuote = replyQuote }
    if let viewOnce { copy.viewOnce = viewOnce }
    return copy
  }
}

/// What the clean-up after a commit was asked to do.
private final class Effects: Sendable {
  private struct State: Sendable {
    var files: [String] = []
    var clears = 0
    var packed: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var files: [String] { state.withLock { $0.files } }
  var clears: Int { state.withLock { $0.clears } }
  var packed: [String] { state.withLock { $0.packed } }

  func record(files: [String]) { state.withLock { $0.files += files } }
  func recordClear() { state.withLock { $0.clears += 1 } }
  func record(packed id: String) { state.withLock { $0.packed.append(id) } }
}
