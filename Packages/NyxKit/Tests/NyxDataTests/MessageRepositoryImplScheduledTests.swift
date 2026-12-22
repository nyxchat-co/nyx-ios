import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The scheduled send of `MessageRepositoryImpl` over the real tables: nyx-android's
/// `MessageRepositoryImplScheduledTest`. A scheduled message is a `scheduled` row and nothing else
/// (no frame, no packing, no upload) until its send claims it by compare-and-set and gives it to
/// the path every message takes; the timer and "Send now" claim it once between them.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplScheduledTests {
  static let directId = "direct-1"
  static let groupId = "group-1"
  static let messageId = "message-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let scheduledFor: Int64 = 9_000_000
  static let sentAt: Int64 = 9_000_500

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness(wallMillis: 5_000)
    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    harness.socket.stub { $0.sendRouted = { _ in } }
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ], timestamp: 5_000),
      conversationRecord(
        id: Self.groupId, type: .group, name: "Projekat",
        participants: [participant("did:key:zOurGroup00000000000", "Alice", isCurrentUser: true)]))
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func row() async throws -> MessageRecord? {
    try await harness.db.messages.getMessageById(Self.messageId)
  }

  private func scheduled(
    id: String = messageId, conversationId: String = directId, at: Int64 = scheduledFor,
    content: String = "Good morning"
  ) -> Message {
    Message(
      id: id, conversationId: conversationId, senderId: Self.ourDid, content: content,
      timestamp: at, status: .scheduled, type: .text, scheduledAt: at)
  }

  private func conversationTime() async throws -> Int64? {
    try await harness.db.conversations.getConversationById(Self.directId)?.timestamp
  }

  // MARK: Nothing leaves before the time

  @Test("stores a scheduled message with its time, and packs, sends and moves nothing")
  func storesAndWaits() async throws {
    _ = try await repository.storeScheduled(scheduled())

    let stored = try #require(try await row())
    #expect(stored.status == MessageStatus.scheduled.rawValue)
    #expect(stored.scheduledAt == Self.scheduledFor)
    #expect(stored.timestamp == Self.scheduledFor)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.socket.calls.isEmpty)
    #expect(try await conversationTime() == 5_000)
    // ...and the sweeps that pick up sending rows leave it
    #expect(
      try await repository.failStaleSendingMessages(olderThan: Self.scheduledFor + 1_000_000) == 0)
    #expect(try await row()?.status == MessageStatus.scheduled.rawValue)
  }

  @Test(
    "keeps a scheduled message whose preparation failed out of the outbox, so it does not go early")
  func failedScheduledStaysOutOfTheOutbox() async throws {
    _ = try await repository.storeScheduled(scheduled())
    var plain = message("plain-failed", in: Self.directId, from: Self.ourDid, status: .failed)
    plain.timestamp = 1_000
    try await harness.db.store(plain)

    #expect(
      try await harness.db.messages.failScheduled(messageId: Self.messageId, now: Self.sentAt) == 1)

    let failed = try #require(try await row())
    #expect(failed.status == MessageStatus.failed.rawValue)
    #expect(failed.scheduledAt == Self.scheduledFor)
    #expect(try await repository.getFailedMessages().map(\.id) == ["plain-failed"])
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("sends a failed scheduled message at the user's retry, and takes its schedule away")
  func retryTakesTheScheduleAway() async throws {
    _ = try await repository.storeScheduled(scheduled())
    _ = try await harness.db.messages.failScheduled(messageId: Self.messageId, now: Self.sentAt)

    _ = try await repository.resendMessage(messageId: Self.messageId)

    #expect(harness.navia.chatPacks.map(\.to) == [Self.bobDid])
    let sent = try #require(try await row())
    #expect(sent.status == MessageStatus.sent.rawValue)
    #expect(sent.scheduledAt == nil)
  }

  @Test("does not send, claim or wake for a scheduled row that was erased")
  func erasedRowIsIgnored() async throws {
    var erased = MessageMapper.toEntity(scheduled())
    erased.deletedAt = 5
    erased.content = ""
    try await harness.db.messages.insertMessage(erased)

    #expect(try await repository.dueMessages(now: .max).isEmpty)
    #expect(try await firstValue(of: repository.observeNextScheduledAt()) == nil)
    #expect(try await repository.sendScheduled(Self.messageId, at: Self.sentAt) == nil)
    #expect(harness.navia.packs.isEmpty)
  }

  // MARK: The send at the time

  @Test("sends a due text through the normal path, stamped with the time of the send")
  func sendsADueText() async throws {
    _ = try await repository.storeScheduled(scheduled())

    let sent = try await repository.sendScheduled(Self.messageId, at: Self.sentAt)

    #expect(sent?.id == Self.messageId)
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(harness.navia.chatPacks.count == 1)
    #expect(pack.to == Self.bobDid)
    #expect(pack.body == "Good morning")
    let after = try #require(try await row())
    #expect(after.status == MessageStatus.sent.rawValue)
    #expect(after.timestamp == Self.sentAt)
    #expect(after.scheduledAt == nil)
    // The chat's own time moves now, not when it was scheduled
    #expect(try await conversationTime() == Self.sentAt)
  }

  @Test("takes the lifetime of the chat at the time of the send, not of the schedule")
  func takesTheLifetimeAtTheSend() async throws {
    _ = try await repository.storeScheduled(scheduled())
    #expect(try await row()?.ttlSecs == nil)
    _ = try await harness.db.conversations.updateDisappear(
      conversationId: Self.directId, secs: 3_600, rev: 1, expectedSecs: 0, expectedRev: 0)

    _ = try await repository.sendScheduled(Self.messageId, at: Self.sentAt)

    #expect(try await row()?.ttlSecs == 3_600)
  }

  @Test(
    "claims a scheduled message once between the timer and Send now, and not a message that is not scheduled"
  )
  func claimsOnce() async throws {
    _ = try await repository.storeScheduled(scheduled())
    try await harness.db.store(
      message("plain", in: Self.directId, from: Self.ourDid, at: 1_000, status: .sent))

    let first = try await repository.sendScheduled(Self.messageId, at: Self.sentAt)
    let second = try await repository.sendScheduled(Self.messageId, at: Self.sentAt + 1)
    let plain = try await repository.sendScheduled("plain", at: Self.sentAt)

    #expect(first != nil)
    #expect(second == nil)
    #expect(plain == nil)
    #expect(harness.navia.chatPacks.count == 1)
    #expect(try await row()?.timestamp == Self.sentAt)
  }

  @Test("fails a scheduled message of a conversation that closed, with no frame and no upload")
  func failsInAClosedChat() async throws {
    var attachment = scheduled(conversationId: Self.groupId)
    attachment.type = .file
    attachment.content = ""
    try await harness.db.store(attachment)
    harness.attachments.stub { $0.hasItems = { _ in true } }
    try await repository.updateConversationStatus(conversationId: Self.groupId, status: .closed)

    #expect(try await repository.sendScheduled(Self.messageId, at: Self.sentAt) == nil)

    #expect(try await row()?.status == MessageStatus.failed.rawValue)
    #expect(harness.navia.packs.isEmpty)
    #expect(!harness.attachments.calls.contains(.resumeClaimed(Self.messageId)))
  }

  @Test("hands an attachment message to the transfer layer and moves its items with it")
  func handsAnAttachmentOver() async throws {
    var attachment = scheduled()
    attachment.type = .file
    attachment.content = ""
    try await harness.db.store(attachment)
    try await harness.db.attachments.insertAttachments([
      AttachmentRecord(
        id: "item-1", messageId: Self.messageId, conversationId: Self.directId,
        messageTimestamp: Self.scheduledFor, itemIndex: 0, kind: "FILE", mediaType: "text/plain",
        size: 10, paddedSize: 10, transferState: "ENCRYPTED")
    ])
    harness.attachments.stub {
      $0.hasItems = { _ in true }
      $0.resumeClaimed = { _ in .transfer }
    }

    _ = try await repository.sendScheduled(Self.messageId, at: Self.sentAt)

    // sending, the transfer layer asked to go on, and no descriptor packed yet
    #expect(try await row()?.status == MessageStatus.sending.rawValue)
    #expect(harness.attachments.calls.contains(.resumeClaimed(Self.messageId)))
    #expect(harness.navia.packs.isEmpty)
    #expect(
      try await harness.db.attachments.getAttachment("item-1")?.messageTimestamp == Self.sentAt)
  }

  // MARK: The menu

  @Test("moves a scheduled message to another time, its items with it")
  func reschedules() async throws {
    try await harness.db.store(scheduled())
    try await harness.db.attachments.insertAttachments([
      AttachmentRecord(
        id: "item-1", messageId: Self.messageId, conversationId: Self.directId,
        messageTimestamp: Self.scheduledFor, itemIndex: 0, kind: "FILE", mediaType: "text/plain",
        size: 10, paddedSize: 10, transferState: "ENCRYPTED")
    ])

    #expect(try await repository.reschedule(Self.messageId, at: Self.scheduledFor + 60_000))

    let moved = try #require(try await row())
    #expect(moved.scheduledAt == Self.scheduledFor + 60_000)
    #expect(moved.timestamp == Self.scheduledFor + 60_000)
    #expect(
      try await harness.db.attachments.getAttachment("item-1")?.messageTimestamp
        == Self.scheduledFor + 60_000)
  }

  @Test("refuses to move, edit or cancel a message that was sent meanwhile")
  func refusesOnceSent() async throws {
    _ = try await repository.storeScheduled(scheduled())
    _ = try await repository.sendScheduled(Self.messageId, at: Self.sentAt)

    #expect(
      try await repository.reschedule(Self.messageId, at: Self.scheduledFor + 60_000) == false)
    #expect(try await repository.editText(Self.messageId, text: "Changed") == false)
    #expect(try await repository.cancel(Self.messageId) == false)
    #expect(try await row()?.content == "Good morning")
    #expect(try await row()?.status == MessageStatus.sent.rawValue)
  }

  @Test("replaces the text of a scheduled message and drops a preview whose link left the text")
  func editsTheText() async throws {
    var withPreview = scheduled(content: "see https://example.org/a")
    withPreview.linkPreview = LinkPreview(
      url: "https://example.org/a", title: "Example", thumb: [0xFF, 0xD8, 0xFF, 1])
    _ = try await repository.storeScheduled(withPreview)

    #expect(try await repository.editText(Self.messageId, text: "see https://example.org/a now"))
    #expect(try await row()?.linkPreview != nil)
    #expect(try await harness.db.messages.thumbOf(messageId: Self.messageId) != nil)

    #expect(
      try await repository.editText(Self.messageId, text: "see https://example.org/a\u{301} now"))
    #expect(try await row()?.linkPreview != nil)

    #expect(try await repository.editText(Self.messageId, text: "Changed"))
    let edited = try #require(try await row())
    #expect(edited.content == "Changed")
    #expect(edited.linkPreview == nil)
    #expect(try await harness.db.messages.thumbOf(messageId: Self.messageId) == nil)
    #expect(edited.editedAt == nil)
    #expect(edited.status == MessageStatus.scheduled.rawValue)
  }

  @Test(
    "deletes a scheduled text with nothing to tell anybody, and an attachment message through the transfer layer"
  )
  func cancels() async throws {
    _ = try await repository.storeScheduled(scheduled())
    _ = try await repository.storeScheduled(scheduled(id: "with-items"))
    harness.attachments.stub {
      $0.hasItems = { $0 == "with-items" }
      $0.cancel = { _ in true }
    }

    #expect(try await repository.cancel(Self.messageId))
    #expect(try await repository.cancel("with-items"))

    #expect(try await row() == nil)
    #expect(harness.attachments.calls.contains(.cancel("with-items")))
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.socket.calls.isEmpty)
  }

  @Test("deletes a scheduled message when the user deletes it, as cancel does")
  func deleteMessageCancels() async throws {
    _ = try await repository.storeScheduled(scheduled())

    try await repository.deleteMessage(messageId: Self.messageId)

    #expect(try await row() == nil)
  }

  // MARK: The queue

  @Test(
    "lists the due messages by the time they were scheduled for, ties by id, and reports the earliest time"
  )
  func queue() async throws {
    #expect(try await firstValue(of: repository.observeNextScheduledAt()) == nil)
    for (id, at) in [
      ("late", 3_000), ("early", 1_000), ("later", 9_000), ("tied-b", 2_000), ("tied-a", 2_000),
    ] {
      _ = try await repository.storeScheduled(scheduled(id: id, at: Int64(at)))
    }

    #expect(
      try await repository.dueMessages(now: 3_000).map(\.id) == [
        "early", "tied-a", "tied-b", "late",
      ])
    #expect(try await firstValue(of: repository.observeNextScheduledAt()) == 1_000)

    _ = try await repository.cancel("early")
    #expect(try await firstValue(of: repository.observeNextScheduledAt()) == 2_000)
  }

  @Test("takes scheduled messages with the chat when it is deleted")
  func deleteChatTakesThem() async throws {
    _ = try await repository.storeScheduled(scheduled())

    try await repository.deleteConversation(Self.directId)

    #expect(try await row() == nil)
    #expect(try await firstValue(of: repository.observeNextScheduledAt()) == nil)
  }

  // MARK: The rest of the app does not see it as sent

  @Test("leaves a scheduled message out of the chat preview, a clear and the auto-delete")
  func restOfTheAppLeavesItAlone() async throws {
    try await harness.db.store(
      message("sent", in: Self.directId, from: Self.ourDid, content: "hi", at: 1_000, status: .sent)
    )
    _ = try await repository.storeScheduled(scheduled(at: 10))

    #expect(
      try await harness.db.messages.getLatestMessageForConversation(Self.directId)?.id == "sent")
    _ = try await harness.db.messages.deleteClearableMessages(Self.directId, now: 0)
    _ = try await harness.db.messages.deleteAutoDeletableMessages(before: .max, now: 0)
    #expect(try await row() != nil)
  }
}
