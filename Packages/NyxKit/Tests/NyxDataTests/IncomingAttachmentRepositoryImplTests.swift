import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments
@testable import NyxData

/// `IncomingAttachmentRepositoryImpl` (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"): a received descriptor stored as its message, its items and their
/// previews in one transaction, or nothing at all; the items a whistle thread refuses; and a
/// gateway's fetch reports, which mark a fetched item's blob for deletion and wake the deletes.
///
/// nyx-android's `IncomingAttachmentRepositoryImplTest`, case for case, over a real SQLCipher
/// database where it runs Room in memory.
@Suite(.timeLimit(.minutes(1)))
final class IncomingAttachmentRepositoryImplTests: Sendable {
  static let directID = "direct-1"
  static let groupID = "group-1"
  static let whistleID = "whistle-1"
  static let messageID = "828bf428-6dd5-4a16-9028-812b700303b2"
  static let now: Int64 = 1_700_000_000_000
  static let blob = "0m2JeFP9JgrI1NtrYYWwSg"
  static let otherBlob = "iy7Z1u_E9jHEhjwiMU7tpg"
  static let lastBlob = "K3wQ8nVb2xYp5rTz7uLs1A"
  static let key = Data(repeating: 1, count: 32)
  static let digest = Data(repeating: 2, count: 32)
  static let thumb = Data(TestJpeg.header(width: 96, height: 64))
  static let waveform = Data((0..<64).map { UInt8($0) })

  let db: TestDatabase

  /// How often the repository woke the deletes of fetched blobs.
  let fetchedWakes = OSAllocatedUnfairLock(initialState: 0)

  init() async throws {
    db = try TestDatabase()
    try await db.insert(
      testConversation(Self.directID), testConversation(Self.groupID, type: .group),
      testConversation(Self.whistleID, type: .whistle))
  }

  private var attachments: AttachmentStore { AttachmentStore(database: db.database) }

  private func repository(
    _ transaction: (any DatabaseTransactionRunner)? = nil, clock: any NyxClock = SystemClock()
  ) -> IncomingAttachmentRepositoryImpl {
    let wakes = fetchedWakes
    return IncomingAttachmentRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      attachmentStore: attachments,
      transaction: transaction ?? GRDBTransactionRunner(database: db.database),
      onFetched: { _ in wakes.withLock { $0 += 1 } }, clock: clock)
  }

  @discardableResult
  private func store(
    _ body: JSONObject,
    conversation: Conversation = IncomingAttachmentRepositoryImplTests.conversation(
      directID, .direct),
    bodyBytes: Int? = nil,
    repository: IncomingAttachmentRepositoryImpl? = nil
  ) async throws -> DescriptorStoreResult {
    try await (repository ?? self.repository()).storeDescriptor(
      conversation: conversation, messageId: Self.messageID, wireId: Self.messageID,
      senderDid: testPeerDID, body: body,
      bodyBytes: try bodyBytes ?? Self.byteCount(body), receivedAt: Self.now)
  }

  // MARK: - storing

  @Test("should store the message, every item and their previews")
  func storesEverything() async throws {
    // When
    let result = try await store(
      Self.body(
        Self.imageItem(), Self.voiceItem(), Self.fileItem(),
        text: "The second page is the one I meant."))

    // Then - the message, filed like a text, the caption in content, typed by its first item
    #expect(result == .stored)
    let message = try #require(try await db.messages.getMessageById(Self.messageID))
    #expect(message.conversationId == Self.directID)
    #expect(message.senderId == testPeerDID)
    #expect(message.content == "The second page is the one I meant.")
    #expect(message.timestamp == Self.now)
    #expect(message.status == MessageStatus.delivered.rawValue)
    #expect(message.type == MessageType.image.rawValue)

    // and the items in descriptor order, each REMOTE with what opens and checks its blob
    let items = try await attachments.getAttachmentsForMessage(Self.messageID)
    #expect(items.map(\.kind) == ["IMAGE", "VOICE", "FILE"])
    #expect(items.map(\.itemIndex) == [0, 1, 2])
    for item in items { #expect(item.transferState == TransferState.remote.rawValue) }
    // ...each filed under its message's conversation and time, as the media screen reads them
    #expect(Set(items.map(\.conversationId)) == [Self.directID])
    #expect(Set(items.map(\.messageTimestamp)) == [Self.now])
    let image = try #require(items.first)
    #expect(image.mediaType == "image/jpeg")
    #expect(image.blobId == Self.blob)
    #expect(image.blobKey == Self.key)
    #expect(image.digest == Self.digest)
    #expect(image.size == 482_113)
    #expect(image.paddedSize == 483_328)
    #expect(image.width == 1_920)
    #expect(image.height == 1_440)
    #expect(image.localFile == nil, "nothing downloaded yet")
    #expect(image.peerFetchState == nil, "a received item has no gateway report")
    #expect(items[1].durationMs == 7_400)
    #expect(items[2].filename == "Q3 report.pdf")
    #expect(
      !items.contains { $0.id == Self.blob || $0.id == Self.otherBlob },
      "local ids, never the blob id")

    // and the previews as they arrived, undecoded
    #expect(try await attachments.getPreview(image.id)?.thumb == Self.thumb)
    #expect(try await attachments.getPreview(items[1].id)?.waveform == Self.waveform)
    #expect(try await attachments.getPreview(items[2].id) == nil)

    // and the conversation moves as for a text
    let conversation = try #require(try await db.conversations.getConversationById(Self.directID))
    #expect(conversation.timestamp == Self.now)
    #expect(conversation.unreadCount == 1)
  }

  @Test("should write the message, the items and the previews in one transaction")
  func writesInOneTransaction() async throws {
    // Given - a transaction that fails as it commits
    let failing = FailingCommitRunner(inner: GRDBTransactionRunner(database: db.database))

    // When
    _ = try? await store(
      Self.body(Self.imageItem(), Self.voiceItem()), repository: repository(failing))

    // Then - none of it is left
    #expect(try await db.messages.getMessageById(Self.messageID) == nil)
    #expect(try await attachments.getAttachmentsForMessage(Self.messageID).isEmpty)
    let conversation = try #require(try await db.conversations.getConversationById(Self.directID))
    #expect(conversation.unreadCount == 0)
    #expect(conversation.timestamp == 0)
  }

  @Test("should type the message by its first item")
  func typesByFirstItem() async throws {
    let cases: [(JSONObject, MessageType)] = [
      (Self.voiceItem(), .audio), (Self.videoItem(), .video), (Self.fileItem(), .file),
    ]
    for (index, (item, type)) in cases.enumerated() {
      // When
      _ = try await repository().storeDescriptor(
        conversation: Self.conversation(Self.directID, .direct), messageId: "m\(index)",
        wireId: "m\(index)", senderDid: testPeerDID, body: Self.body(item, Self.imageItem()),
        bodyBytes: 1_000,
        receivedAt: Self.now)

      // Then
      #expect(try await db.messages.getMessageById("m\(index)")?.type == type.rawValue)
    }
  }

  @Test("should store no caption as empty content")
  func storesNoCaptionAsEmpty() async throws {
    // When
    try await store(Self.body(Self.fileItem()))

    // Then
    #expect(try await db.messages.getMessageById(Self.messageID)?.content == "")
  }

  // MARK: - timer and view once

  @Test("should store the descriptor's timer as the message's own lifetime")
  func storesTheTimerAsTheLifetime() async throws {
    var body = Self.body(Self.imageItem())
    body["timer"] = .object(JSONObject(["secs": .integer(86_400), "rev": .integer(3)]))

    try await store(body)

    let message = try #require(try await db.messages.getMessageById(Self.messageID))
    #expect(message.ttlSecs == 86_400)
    #expect(message.viewOnce == false)
  }

  /// A descriptor our other device wrote two hours ago.
  private func storeSent(timerSecs: Int64, sentAt: Int64?) async throws -> DescriptorStoreResult {
    var body = Self.body(Self.imageItem())
    body["timer"] = .object(JSONObject(["secs": .integer(timerSecs), "rev": .integer(3)]))
    return try await repository(clock: ManualClock(wallMillis: Self.now)).storeSentDescriptor(
      conversation: Self.conversation(Self.directID, .direct), messageId: Self.messageID,
      wireId: "wire-sent", ourDid: "did:peer:2.EzOurs", body: body,
      bodyBytes: try Self.byteCount(body), at: Self.now - 7_200_000, sentAt: sentAt)
  }

  @Test(
    "should count a sent descriptor's lifetime from when it left, and from now where nothing says",
    arguments: [(now - 1_000, now + 59_000), (nil, now + 60_000), (now + 5_000, now + 60_000)]
      as [(Int64?, Int64)])
  func startsTheClockOfASentDescriptor(sentAt: Int64?, goes: Int64) async throws {
    #expect(try await storeSent(timerSecs: 60, sentAt: sentAt) == .stored)

    #expect(try await db.messages.getMessageById(Self.messageID)?.expiresAt == goes)
  }

  @Test("should store nothing of a sent descriptor whose time is over but what a sweep leaves")
  func storesNoSentDescriptorThatIsOver() async throws {
    #expect(try await storeSent(timerSecs: 60, sentAt: Self.now - 60_000) == .tombstoned)

    #expect(try await db.messages.getMessageById(Self.messageID) == nil)
    #expect(try await attachments.getAttachmentsForMessage(Self.messageID).isEmpty)
    #expect(
      try await db.messages.isTombstoned(
        senderDid: "did:peer:2.EzOurs", wireId: "wire-sent", now: Self.now))
    let chat = try #require(try await db.conversations.getConversationById(Self.directID))
    #expect(chat.disappearSecs == 60)
  }

  @Test("should store no lifetime for a timer that is off")
  func storesNoLifetimeForAnOffTimer() async throws {
    var body = Self.body(Self.imageItem())
    body["timer"] = .object(JSONObject(["secs": .integer(0), "rev": .integer(2)]))

    try await store(body)

    #expect(try await db.messages.getMessageById(Self.messageID)?.ttlSecs == nil)
  }

  @Test("should store no lifetime for a timer that cannot be read")
  func storesNoLifetimeForAnUnreadableTimer() async throws {
    var body = Self.body(Self.imageItem())
    body["timer"] = .object(JSONObject(["secs": .string("60"), "rev": .integer(1)]))

    #expect(try await store(body) == .stored)

    #expect(try await db.messages.getMessageById(Self.messageID)?.ttlSecs == nil)
  }

  @Test("should store no lifetime for a timer in a whistle thread")
  func storesNoLifetimeInAWhistleThread() async throws {
    var body = Self.body(Self.imageItem())
    body["timer"] = .object(JSONObject(["secs": .integer(86_400), "rev": .integer(3)]))

    let result = try await store(
      body, conversation: Self.conversation(Self.whistleID, .whistle))

    #expect(result == .stored)
    #expect(try await db.messages.getMessageById(Self.messageID)?.ttlSecs == nil)
  }

  @Test("should store a view-once message with its flag and no preview")
  func storesAViewOnceMessage() async throws {
    var body = Self.body(Self.imageItem())
    body["view_once"] = .bool(true)

    let result = try await store(body)

    #expect(result == .stored)
    let message = try #require(try await db.messages.getMessageById(Self.messageID))
    #expect(message.viewOnce)
    #expect(message.type == MessageType.image.rawValue)
    let items = try await attachments.getAttachmentsForMessage(Self.messageID)
    #expect(items.count == 1)
    #expect(try await attachments.getPreview(try #require(items.first).id) == nil)
  }

  @Test("should store nothing for a view-once shape the codec drops")
  func storesNothingForAMalformedViewOnce() async throws {
    var twoItems = Self.body(Self.imageItem(), Self.imageItem())
    twoItems["view_once"] = .bool(true)
    #expect(try await store(twoItems) == .invalid)

    var whistle = Self.body(Self.imageItem())
    whistle["view_once"] = .bool(true)
    #expect(
      try await store(whistle, conversation: Self.conversation(Self.whistleID, .whistle))
        == .invalid)

    var notBoolean = Self.body(Self.imageItem())
    notBoolean["view_once"] = .integer(1)
    #expect(try await store(notBoolean) == .invalid)
    #expect(try await db.messages.getMessageById(Self.messageID) == nil)
  }

  // MARK: - what is stored nowhere

  @Test("should store nothing at all for a descriptor that fails validation")
  func storesNothingForInvalid() async throws {
    var versionTwo = Self.body(Self.fileItem())
    versionTwo["v"] = .integer(2)
    var badBlob = Self.fileItem()
    badBlob["blob"] = .string("short")
    var bmp = Self.imageItem()
    bmp["media_type"] = .string("image/bmp")
    var noDuration = Self.voiceItem()
    noDuration["duration_ms"] = nil
    let invalid: [(String, JSONObject)] = [
      ("eleven items", Self.body(items: Array(repeating: Self.fileItem(), count: 11))),
      ("no items", Self.body(items: [])),
      ("version 2", versionTwo),
      ("a bad blob id", Self.body(badBlob)),
      ("an image as bmp", Self.body(bmp)),
      (
        "a caption over 1 000 characters",
        Self.body(Self.fileItem(), text: String(repeating: "x", count: 1_001))
      ),
      ("a second item that fails", Self.body(Self.fileItem(), noDuration)),
    ]
    for (name, body) in invalid {
      // When
      let result = try await store(body)

      // Then
      #expect(result == .invalid, "\(name)")
      #expect(try await db.messages.getMessageById(Self.messageID) == nil, "\(name)")
      #expect(try await attachments.getAttachmentsForMessage(Self.messageID).isEmpty, "\(name)")
    }
    #expect(try await db.conversations.getConversationById(Self.directID)?.unreadCount == 0)
  }

  @Test("should hold the body to 65 536 bytes by the size it had on the wire")
  func holdsBodyToWireSize() async throws {
    // When - a small body whose text was long, by digits org.json does not keep
    let result = try await store(Self.body(Self.fileItem()), bodyBytes: 65_537)

    // Then
    #expect(result == .invalid)
    #expect(try await db.messages.getMessageById(Self.messageID) == nil)

    // and 65 536 bytes pass
    #expect(try await store(Self.body(Self.fileItem()), bodyBytes: 65_536) == .stored)
  }

  @Test("should take a whistle caption of up to 16 000 characters")
  func takesLongWhistleCaption() async throws {
    // When
    let result = try await store(
      Self.body(Self.orgImage(), text: String(repeating: "x", count: 16_000)),
      conversation: Self.conversation(Self.whistleID, .whistle))

    // Then
    #expect(result == .stored)
  }

  @Test("should write nothing for an id already stored")
  func writesNothingForDuplicate() async throws {
    // Given - the message and its items, stored before
    try await store(Self.body(Self.fileItem()))
    let before = try await attachments.getAttachmentsForMessage(Self.messageID)

    // When - the same id again, with other items
    let result = try await store(Self.body(Self.imageItem(), Self.voiceItem()))

    // Then
    #expect(result == .duplicate)
    #expect(try await attachments.getAttachmentsForMessage(Self.messageID) == before)
    #expect(try await db.conversations.getConversationById(Self.directID)?.unreadCount == 1)
  }

  // MARK: - REFUSED

  @Test(
    "should refuse in a whistle thread every organisation item but an image of the fixed size class"
  )
  func refusesWhistleItems() async throws {
    // When
    let result = try await store(
      Self.body(Self.orgImage(), Self.imageItem(), Self.fileItem(), Self.voiceItem()),
      conversation: Self.conversation(Self.whistleID, .whistle))

    // Then - the message itself is stored and receipted all the same
    #expect(result == .stored)
    #expect(
      try await attachments.getAttachmentsForMessage(Self.messageID).map(\.transferState)
        == [TransferState.remote, .refused, .refused, .refused].map(\.rawValue))
  }

  @Test(
    "should refuse in a whistle thread an item of every other kind even at the fixed size class, and take a PNG image at it"
  )
  func refusesOtherKindsAtSizeClass() async throws {
    // When - every kind at exactly 2 097 152, the image as a PNG, and an image one size class below
    var png = Self.item("image", "image/png", 1_000_000, 2_097_152)
    png["width"] = .integer(2_048)
    png["height"] = .integer(1_536)
    var voice = Self.item("voice", "audio/mp4", 1_000_000, 2_097_152)
    voice["duration_ms"] = .integer(7_400)
    let file = Self.item("file", "application/pdf", 1_000_000, 2_097_152, blob: Self.otherBlob)
    var video = Self.item("video", "video/mp4", 1_000_000, 2_097_152)
    video["width"] = .integer(1_280)
    video["height"] = .integer(720)
    video["duration_ms"] = .integer(9_000)
    var smaller = Self.item("image", "image/jpeg", 1_000_000, 2_097_151)
    smaller["width"] = .integer(2_048)
    smaller["height"] = .integer(1_536)
    let result = try await store(
      Self.body(png, voice, file, video, smaller),
      conversation: Self.conversation(Self.whistleID, .whistle))

    // Then - the message stored, and only the image of the size class waits for a tap
    #expect(result == .stored)
    #expect(
      try await attachments.getAttachmentsForMessage(Self.messageID).map(\.transferState)
        == [TransferState.remote, .refused, .refused, .refused, .refused].map(\.rawValue))
  }

  @Test("should take every kind this build receives in a direct or group conversation")
  func takesEveryKindOutsideWhistles() async throws {
    // When
    try await store(
      Self.body(Self.imageItem(), Self.videoItem(), Self.voiceItem(), Self.fileItem()),
      conversation: Self.conversation(Self.groupID, .group))

    // Then
    let items = try await attachments.getAttachmentsForMessage(Self.messageID)
    #expect(items.count == 4)
    for item in items { #expect(item.transferState == TransferState.remote.rawValue) }
    #expect(Set(items.map(\.conversationId)) == [Self.groupID])
    #expect(Set(items.map(\.messageTimestamp)) == [Self.now])
  }

  // MARK: - fetch-status

  @Test("should record a gateway report once per item and ignore indices with no item")
  func recordsReportOncePerItem() async throws {
    // Given - a message this device sent in a whistle thread, with two items
    try await db.messages.insertMessage(
      testMessage("sent", status: .delivered, conversationId: Self.whistleID))
    try await attachments.insertAttachments([
      testItem("a", "sent", .uploaded, index: 0), testItem("b", "sent", .uploaded, index: 1),
    ])

    // When
    let moved = try await repository().applyFetchStatus(
      messageId: "sent", items: [0: .fetched, 7: .refused])

    // Then
    #expect(moved == 1)
    #expect(
      try await attachments.getAttachment("a")?.peerFetchState == PeerFetchState.fetched.rawValue)
    #expect(try await attachments.getAttachment("b")?.peerFetchState == nil)

    // When - a repeat, and a later report that says otherwise
    let again = try await repository().applyFetchStatus(
      messageId: "sent", items: [0: .corrupt, 1: .expired])

    // Then - the first report stands
    #expect(again == 1)
    #expect(
      try await attachments.getAttachment("a")?.peerFetchState == PeerFetchState.fetched.rawValue)
    #expect(
      try await attachments.getAttachment("b")?.peerFetchState == PeerFetchState.expired.rawValue)
  }

  @Test(
    "should mark a fetched item's blob for deletion in the same write and wake the deletes once")
  func marksFetchedAndWakesOnce() async throws {
    // Given - a message this device sent in a whistle thread: two uploaded items and one with no
    // blob
    try await db.messages.insertMessage(
      testMessage("sent", status: .delivered, conversationId: Self.whistleID))
    try await attachments.insertAttachments([
      testItem("a", "sent", .uploaded, index: 0, blobId: Self.blob),
      testItem("b", "sent", .uploaded, index: 1, blobId: Self.otherBlob),
      testItem("c", "sent", .uploaded, index: 2),
    ])

    // When - the first fetched, the second refused, the third fetched
    _ = try await repository().applyFetchStatus(
      messageId: "sent", items: [0: .fetched, 1: .refused, 2: .fetched])

    // Then - only the fetched item with a blob owes a delete, and the deletes were woken once
    #expect(
      try await attachments.getAttachment("a")?.peerDeleteState == PeerDeleteState.pending.rawValue)
    #expect(try await attachments.getAttachment("b")?.peerDeleteState == nil)
    #expect(try await attachments.getAttachment("c")?.peerDeleteState == nil)
    #expect(fetchedWakes.withLock { $0 } == 1)

    // When - the report again
    _ = try await repository().applyFetchStatus(messageId: "sent", items: [0: .fetched])

    // Then - nothing moved, so nothing is woken
    #expect(fetchedWakes.withLock { $0 } == 1)
  }

  @Test("should leave a deleted blob's marker as it is when a later report names its item")
  func leavesDoneMarker() async throws {
    // Given - an item whose blob was already deleted
    try await db.messages.insertMessage(
      testMessage("sent", status: .delivered, conversationId: Self.whistleID))
    var deleted = testItem("a", "sent", .uploaded, blobId: Self.blob)
    deleted.peerFetchState = PeerFetchState.fetched.rawValue
    deleted.peerDeleteState = PeerDeleteState.done.rawValue
    try await attachments.insertAttachments([deleted])

    // When
    _ = try await repository().applyFetchStatus(messageId: "sent", items: [0: .fetched])

    // Then
    #expect(
      try await attachments.getAttachment("a")?.peerDeleteState == PeerDeleteState.done.rawValue)
    #expect(fetchedWakes.withLock { $0 } == 0)
  }

  @Test("should record no report as a state of its own")
  func recordsNoReportAsNothing() async throws {
    // Given
    try await db.messages.insertMessage(
      testMessage("sent", status: .delivered, conversationId: Self.whistleID))
    try await attachments.insertAttachments([testItem("a", "sent", .uploaded)])

    // When
    let moved = try await repository().applyFetchStatus(
      messageId: "sent", items: [0: PeerFetchState.none])

    // Then - NONE is the absence of a report, never one
    #expect(moved == 0)
    #expect(try await attachments.getAttachment("a")?.peerFetchState == nil)
  }

  // MARK: - iOS

  @Test("should build the deletes on the first item fetched only, and wake them on each one")
  func buildsDeletesOnFirstFetch() async throws {
    // Given - the public init, whose deletes are built on first use
    try await insertFetchable()
    let grants = DeletingGrants()
    let built = OSAllocatedUnfairLock(initialState: [WhistleBlobDeletes]())
    let build = deletesBuilder(grants)
    let repository = repository(blobDeletes: {
      let deletes = build()
      built.withLock { $0.append(deletes) }
      return deletes
    })

    // When - a report that fetches nothing
    _ = try await repository.applyFetchStatus(messageId: "sent", items: [2: .refused])

    // Then - nothing is built
    #expect(built.withLock { $0 }.isEmpty)

    // When - a report that fetches an item
    _ = try await repository.applyFetchStatus(messageId: "sent", items: [0: .fetched])

    // Then - the deletes are built and woken: the item's blob is deleted
    let first = try #require(built.withLock { $0 }.first)
    try #require(await waitUntil { first.passCount >= 1 })
    #expect(grants.deleted == [Self.blob])
    #expect(
      try await attachments.getAttachment("a")?.peerDeleteState == PeerDeleteState.done.rawValue)

    // When - a report that fetches another item
    _ = try await repository.applyFetchStatus(messageId: "sent", items: [1: .fetched])

    // Then - the same deletes are woken again, and none is built
    try #require(await waitUntil { first.passCount >= 2 })
    #expect(built.withLock { $0.count } == 1)
    #expect(grants.deleted == [Self.blob, Self.otherBlob])
    #expect(
      try await attachments.getAttachment("b")?.peerDeleteState == PeerDeleteState.done.rawValue)
  }

  @Test("should build the deletes again on the next item fetched after a build that threw")
  func buildsDeletesAgainAfterThrow() async throws {
    // Given - deletes whose first build throws
    try await insertFetchable()
    let grants = DeletingGrants()
    let builds = OSAllocatedUnfairLock(initialState: 0)
    let built = OSAllocatedUnfairLock(initialState: [WhistleBlobDeletes]())
    let build = deletesBuilder(grants)
    let repository = repository(blobDeletes: {
      let count = builds.withLock { count in
        count += 1
        return count
      }
      if count == 1 { throw TestFailure("no deletes") }
      let deletes = build()
      built.withLock { $0.append(deletes) }
      return deletes
    })

    // When - a report that fetches an item: what building them throws reaches the caller
    await #expect(throws: TestFailure("no deletes")) {
      try await repository.applyFetchStatus(messageId: "sent", items: [0: .fetched])
    }

    // Then - the item's blob is still owed its delete
    #expect(builds.withLock { $0 } == 1)
    #expect(
      try await attachments.getAttachment("a")?.peerDeleteState == PeerDeleteState.pending.rawValue)

    // When - a report that fetches another item
    _ = try await repository.applyFetchStatus(messageId: "sent", items: [1: .fetched])

    // Then - they are built again and woken: both blobs are deleted
    #expect(builds.withLock { $0 } == 2)
    let woken = try #require(built.withLock { $0 }.first)
    try #require(await waitUntil { woken.passCount >= 1 })
    #expect(Set(grants.deleted) == [Self.blob, Self.otherBlob])
    #expect(
      try await attachments.getAttachment("a")?.peerDeleteState == PeerDeleteState.done.rawValue)
    #expect(
      try await attachments.getAttachment("b")?.peerDeleteState == PeerDeleteState.done.rawValue)
  }

  /// The repository of the public init, which wakes the deletes `blobDeletes` builds.
  private func repository(
    blobDeletes: @escaping @Sendable () throws -> WhistleBlobDeletes
  ) -> IncomingAttachmentRepositoryImpl {
    IncomingAttachmentRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      attachmentStore: attachments, transaction: GRDBTransactionRunner(database: db.database),
      blobDeletes: blobDeletes)
  }

  /// What builds deletes of the database's items through `grants`, with a usable session, run on
  /// a wake only.
  private func deletesBuilder(_ grants: DeletingGrants) -> @Sendable () -> WhistleBlobDeletes {
    let store = attachments
    let log = RecordingLogSink().log(.attachments)
    let lanes = FakeWhistleBlobLanes()
    lanes.lane = BlobLane(
      grants: grants, uploads: UnusedBlobTransfers(), downloads: UnusedBlobTransfers())
    return {
      WhistleBlobDeletes(
        session: FakeSessionUsable(), store: { store }, lanes: { lanes },
        connections: { AsyncStream { $0.finish() } }, thread: { _ in nil },
        isUp: { _ in false }, awaitUp: { _ in false }, giveUp: { _ in }, maximum: { false },
        turns: ChatTurns(),
        log: log)
    }
  }

  /// A message this device sent to the whistle thread, with three uploaded items a gateway can
  /// report.
  private func insertFetchable() async throws {
    try await db.messages.insertMessage(
      testMessage("sent", status: .delivered, conversationId: Self.whistleID))
    try await attachments.insertAttachments([
      testItem("a", "sent", .uploaded, index: 0, blobId: Self.blob),
      testItem("b", "sent", .uploaded, index: 1, blobId: Self.otherBlob),
      testItem("c", "sent", .uploaded, index: 2, blobId: Self.lastBlob),
    ])
  }

  // MARK: - builders

  private static func conversation(_ id: String, _ type: ConversationType) -> Conversation {
    Conversation(
      id: id, name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }

  private static func body(_ items: JSONObject..., text: String? = nil) -> JSONObject {
    body(items: items, text: text)
  }

  private static func body(items: [JSONObject], text: String? = nil) -> JSONObject {
    var body = JSONObject(["v": .integer(1)])
    if let text { body["text"] = .string(text) }
    body["items"] = .array(JSONArray(items.map(JSONValue.object)))
    return body
  }

  /// `body.toString().toByteArray().size`: the UTF-8 length of its text.
  private static func byteCount(_ body: JSONObject) throws -> Int {
    try #require(body.serialized()).utf8.count
  }

  private static func item(
    _ kind: String, _ mediaType: String, _ size: Int64, _ paddedSize: Int64,
    blob: String = IncomingAttachmentRepositoryImplTests.blob
  ) -> JSONObject {
    JSONObject([
      "kind": .string(kind),
      "media_type": .string(mediaType),
      "blob": .string(blob),
      "alg": .string("nyx-blob-1"),
      "key": .string(Base64Url.encode(key)),
      "digest": .string(Base64Url.encode(digest)),
      "size": .integer(size),
      "padded_size": .integer(paddedSize),
    ])
  }

  private static func imageItem() -> JSONObject {
    var image = item("image", "image/jpeg", 482_113, 483_328)
    image["width"] = .integer(1_920)
    image["height"] = .integer(1_440)
    image["thumb"] = .string(Base64Url.encode(thumb))
    return image
  }

  private static func orgImage() -> JSONObject {
    var image = item("image", "image/jpeg", 1_900_000, 2_097_152)
    image["width"] = .integer(2_048)
    image["height"] = .integer(1_536)
    return image
  }

  private static func voiceItem() -> JSONObject {
    var voice = item("voice", "audio/mp4", 29_600, 30_720)
    voice["duration_ms"] = .integer(7_400)
    voice["waveform"] = .string(Base64Url.encode(waveform))
    return voice
  }

  private static func videoItem() -> JSONObject {
    var video = item("video", "video/mp4", 9_000_000, 9_175_040)
    video["width"] = .integer(1_280)
    video["height"] = .integer(720)
    video["duration_ms"] = .integer(95_000)
    return video
  }

  private static func fileItem() -> JSONObject {
    var file = item("file", "application/pdf", 30_000, 30_720, blob: otherBlob)
    file["filename"] = .string("Q3 report.pdf")
    return file
  }
}

/// A transaction runner whose transaction fails as it commits: the block runs, then the runner
/// throws inside the transaction, which rolls everything back. Android's
/// `database.withTransaction { block(); throw IllegalStateException("commit") }`.
private struct FailingCommitRunner: DatabaseTransactionRunner {
  let inner: GRDBTransactionRunner

  func run<R>(isolation: isolated (any Actor)?, _ block: () async throws -> R) async throws -> R {
    try await inner.run(isolation: isolation) {
      _ = try await block()
      throw TestFailure("commit")
    }
  }
}

/// A `BlobGrants` that grants every delete and records its blob id, and no upload or download.
private final class DeletingGrants: BlobGrants {
  private let state = OSAllocatedUnfairLock(initialState: [String]())

  /// The blob ids of the deletes asked for, in order.
  var deleted: [String] { state.withLock { $0 } }

  func requestUpload(ciphertextSize: Int64, transports: [BlobTransport]) async throws
    -> BlobControlResult<BlobUploadGrant>
  {
    throw TestFailure("no upload")
  }

  func requestDownload(blobId: String, ciphertextSize: Int64, transports: [BlobTransport])
    async throws -> BlobControlResult<BlobDownloadGrant>
  {
    throw TestFailure("no download")
  }

  func delete(blobId: String) async throws -> BlobControlResult<Void> {
    state.withLock { $0.append(blobId) }
    return .success(())
  }
}
