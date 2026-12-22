import Foundation
import NyxDesignSystem
import NyxDomain
import NyxProtocol
import Testing

@testable import FeatureChat

/// The tests of `ChatRowsTests` on replies; arrivals; fixtures; link previews; disappearing messages and view once.
extension ChatRowsTests {
  // MARK: Replies

  @Test("a reply quotes the stored original, not the snippet the sender attached")
  func replyQuotesTheStoredOriginal() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "orig", senderId: Self.aliceDid, timestamp: 1_000, content: "what is stored here"),
        Self.message(
          id: "reply", senderId: Self.ownDid, timestamp: 2_000,
          replyTo: ReplyTo(
            id: "orig", senderId: Self.aliceDid, kind: .text, text: "what the wire said")),
      ],
      currentUserDid: Self.ownDid)

    let quote = try #require(try Self.row(rows, "reply").quote)
    #expect(quote.targetId == "orig")
    #expect(quote.senderId == Self.aliceDid)
    #expect(!quote.isOwn)
    #expect(quote.text == "what is stored here")
    #expect(quote.available)
    #expect(try Self.row(rows, "orig").quote == nil)
  }

  @Test("a quote of our own message is ours, and a media original is quoted by its kind")
  func quoteOfOwnMessageAndMedia() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "voice", senderId: Self.ownDid, timestamp: 1_000,
          attachments: [Self.attachment(id: "v", index: 0, kind: .voice, state: .available)],
          content: ""),
        Self.message(
          id: "reply", senderId: Self.aliceDid, timestamp: 2_000,
          replyTo: ReplyTo(id: "voice", senderId: Self.ownDid, kind: .voice)),
      ],
      currentUserDid: Self.ownDid)

    let quote = try #require(try Self.row(rows, "reply").quote)
    #expect(quote.isOwn)
    #expect(quote.kind == .voice)
    #expect(quote.text == nil)
    #expect(!quote.isUnavailable)
  }

  @Test("an original that is not stored falls back to the wire snippet and is not tappable")
  func missingOriginalFallsBackToTheSnippet() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "reply", senderId: Self.aliceDid, timestamp: 2_000,
          replyTo: ReplyTo(id: "gone", senderId: Self.aliceDid, kind: .text, text: "the old text"))
      ],
      currentUserDid: Self.ownDid)

    let quote = try #require(try Self.row(rows, "reply").quote)
    #expect(quote.text == "the old text")
    #expect(!quote.available)
    #expect(!quote.isUnavailable)
  }

  @Test("an original older than the window is tappable, a deleted one is not")
  func originalOlderThanTheWindow() throws {
    let messages = [
      Self.message(
        id: "to-old", senderId: Self.aliceDid, timestamp: 2_000,
        replyTo: ReplyTo(id: "old", senderId: Self.aliceDid, kind: .text, text: "older text")),
      Self.message(
        id: "to-deleted", senderId: Self.aliceDid, timestamp: 3_000,
        replyTo: ReplyTo(
          id: "deleted", senderId: Self.aliceDid, kind: .text, text: "deleted text")),
    ]

    let rows = buildChatRows(
      messages: messages, currentUserDid: Self.ownDid,
      olderQuoted: [MessageRef(senderId: Self.aliceDid, wireId: "old"): "old-local"])

    let old = try #require(try Self.row(rows, "to-old").quote)
    #expect(old.available)
    #expect(old.targetId == "old-local")
    #expect(old.text == "older text")
    #expect(try #require(try Self.row(rows, "to-deleted").quote).available == false)
  }

  @Test("a deleted message has no row, and its day has no separator when nothing else is on it")
  func deletedMessageIsNotDrawn() {
    let day: Int64 = 86_400_000
    let rows = buildChatRows(
      messages: [
        Self.message(id: "gone", senderId: Self.aliceDid, timestamp: 1_000, deletedAt: 2_000),
        Self.message(id: "kept", senderId: Self.aliceDid, timestamp: 3 * day),
      ],
      currentUserDid: Self.ownDid)

    #expect(rows.map(\.key) == ["msg_kept", "date_\(dayKey(of: 3 * day))"])
  }

  @Test("a quote of a deleted original reads as an unavailable original")
  func quoteOfADeletedOriginal() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "orig", senderId: Self.aliceDid, timestamp: 1_000, content: "",
          deletedAt: 1_500),
        Self.message(
          id: "reply", senderId: Self.ownDid, timestamp: 2_000,
          replyTo: ReplyTo(id: "orig", senderId: Self.aliceDid, kind: .image, text: "was said")),
      ],
      currentUserDid: Self.ownDid)

    let quote = try #require(try Self.row(rows, "reply").quote)
    #expect(!quote.available && quote.isUnavailable)
  }

  @Test("a quote finds its original by sender and wire id, whatever the local id is")
  func quoteResolvesByReference() throws {
    // Two senders hold the wire id "same"; the rows' local ids are their own
    var fromAlice = Self.message(id: "local-a", senderId: Self.aliceDid, timestamp: 1_000)
    fromAlice.wireId = "same"
    fromAlice.wireSenderId = Self.aliceDid
    var fromBob = Self.message(id: "local-b", senderId: Self.bobDid, timestamp: 1_500)
    fromBob.wireId = "same"
    fromBob.wireSenderId = Self.bobDid
    let reply = Self.message(
      id: "reply", senderId: Self.ownDid, timestamp: 2_000,
      replyTo: ReplyTo(id: "same", senderId: Self.bobDid, kind: .text))

    let rows = buildChatRows(messages: [fromAlice, fromBob, reply], currentUserDid: Self.ownDid)

    let quote = try #require(try Self.row(rows, "reply").quote)
    #expect(quote.targetId == "local-b")
    #expect(quote.available)
  }

  @Test("a quote naming another sender than the stored row's shows the snippet of the wire")
  func quoteOfAnotherSenderFallsBack() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "orig", senderId: Self.aliceDid, timestamp: 1_000, content: "what is stored here"),
        Self.message(
          id: "reply", senderId: Self.ownDid, timestamp: 2_000,
          replyTo: ReplyTo(
            id: "orig", senderId: "someone-else", kind: .text, text: "what the wire said")),
      ],
      currentUserDid: Self.ownDid)

    let quote = try #require(try Self.row(rows, "reply").quote)
    #expect(quote.senderId == "someone-else")
    #expect(quote.text == "what the wire said")
    #expect(!quote.available)
  }

  @Test("a quote that names no sender names no original, though a stored row has its wire id")
  func quoteWithNoSenderIsNeverAvailable() throws {
    var stored = Self.message(id: "local-a", senderId: Self.aliceDid, timestamp: 1_000)
    stored.wireId = "same"
    stored.wireSenderId = Self.aliceDid
    let reply = Self.message(
      id: "reply", senderId: Self.ownDid, timestamp: 2_000,
      replyTo: ReplyTo(id: "same", senderId: "", kind: .text, text: "snippet"))

    let rows = buildChatRows(messages: [stored, reply], currentUserDid: Self.ownDid)

    #expect(try #require(try Self.row(rows, "reply").quote).available == false)
  }

  @Test("a missing original with no snippet is unavailable")
  func missingOriginalWithNoSnippet() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "reply", senderId: Self.aliceDid, timestamp: 2_000,
          replyTo: ReplyTo(id: "gone", senderId: Self.aliceDid, kind: .text))
      ],
      currentUserDid: Self.ownDid)

    #expect(try #require(try Self.row(rows, "reply").quote).isUnavailable)
  }

  @Test("a video is quoted as a file, as the wire has no video kind")
  func videoIsQuotedAsAFile() {
    let video = Self.message(
      id: "video", senderId: Self.aliceDid, timestamp: 1_000,
      attachments: [Self.attachment(id: "v", index: 0, kind: .video, state: .available)])

    #expect(replyKindOf(video) == .file)
  }

  // MARK: Arrivals

  @Test(
    "a message that lands in the middle of the list is an arrival though the newest row is the same"
  )
  func middleArrival() {
    let before = buildChatRows(
      messages: [
        Self.message(id: "a", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "c", senderId: Self.aliceDid, timestamp: 3_000),
      ], currentUserDid: Self.ownDid)
    // A message that waited in the mediator's queue is stamped with when it was sent
    let after = buildChatRows(
      messages: [
        Self.message(id: "a", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "b", senderId: Self.aliceDid, timestamp: 2_000),
        Self.message(id: "c", senderId: Self.aliceDid, timestamp: 3_000),
      ], currentUserDid: Self.ownDid)

    #expect(Self.messageIds(after).first == "c")
    #expect(countArrivals(after, known: messageIdsOf(before)) == 1)
  }

  @Test("the first look at the list counts nothing, and our own messages are never arrivals")
  func firstLookCountsNothing() {
    let rows = buildChatRows(
      messages: [
        Self.message(id: "a", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "mine", senderId: Self.ownDid, timestamp: 2_000),
      ], currentUserDid: Self.ownDid)

    #expect(countArrivals(rows, known: nil) == 0)
    #expect(countArrivals(rows, known: []) == 1)
    #expect(countArrivals(rows, known: messageIdsOf(rows)) == 0)
  }

  @Test("only an arrival below the first visible row is counted")
  func onlyBelowFirstVisible() {
    let before = buildChatRows(
      messages: [
        Self.message(id: "a", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "b", senderId: Self.aliceDid, timestamp: 3_000),
      ], currentUserDid: Self.ownDid)
    let after = buildChatRows(
      messages: [
        Self.message(id: "a", senderId: Self.aliceDid, timestamp: 1_000),
        Self.message(id: "old", senderId: Self.aliceDid, timestamp: 2_000),
        Self.message(id: "b", senderId: Self.aliceDid, timestamp: 3_000),
        Self.message(id: "new", senderId: Self.aliceDid, timestamp: 4_000),
      ], currentUserDid: Self.ownDid)
    let known = messageIdsOf(before)
    func index(of id: String) -> Int {
      after.firstIndex { if case .message(let row) = $0 { row.id == id } else { false } } ?? -1
    }

    // The newest is off the bottom of the screen and the older one is above it
    #expect(countArrivals(after, known: known, firstVisibleIndex: index(of: "new") + 1) == 1)
    #expect(countArrivals(after, known: known, firstVisibleIndex: index(of: "old") + 1) == 2)
    // The row the user is looking at is not an arrival they have missed
    #expect(countArrivals(after, known: known, firstVisibleIndex: index(of: "new")) == 0)
  }

  @Test("a delayed message lands in its sent order, ahead of one that arrived earlier")
  func delayedMessageSortsBySentTime() {
    let state = ChatUiState(
      messages: [
        Self.message(id: "arrived-first", senderId: Self.aliceDid, timestamp: 3_000),
        Self.message(id: "delayed", senderId: Self.aliceDid, timestamp: 1_000),
      ])

    #expect(state.sortedMessages.map(\.id) == ["delayed", "arrived-first"])
  }

  // MARK: Fixtures

  static func attachment(
    id: String, index: Int, kind: AttachmentKind, state: TransferState
  ) -> NyxDomain.Attachment {
    NyxDomain.Attachment(
      id: id,
      index: index,
      kind: kind,
      mediaType: kind == .image ? "image/jpeg" : "application/pdf",
      sniffedType: nil,
      filename: kind == .file ? "report.pdf" : nil,
      size: 1_000,
      width: 1600,
      height: 1200,
      durationMs: nil,
      transferState: state,
      transferredBytes: 0,
      peerFetchState: nil)
  }

  // MARK: Link previews

  @Test("previewOf gives the card of a message in a chat")
  func previewOfGivesTheCardOfAMessageInAChat() {
    var withPreview = Self.message(id: "m1", senderId: Self.aliceDid, timestamp: 1_000)
    withPreview.linkPreview = LinkPreview(
      url: "https://example.org/a", title: "Example", pageDescription: "A page", hasThumb: true)

    let card = previewOf(withPreview, isWhistle: false)

    #expect(card?.title == "Example")
    #expect(card?.host == "example.org")
    #expect(card?.hasThumb == true)
    #expect(
      previewOf(
        Self.message(id: "m2", senderId: Self.aliceDid, timestamp: 1_000), isWhistle: false)
        == nil)
  }

  @Test("previewOf gives a whistle message with a link only the domain card")
  func previewOfGivesAWhistleMessageOnlyTheDomainCard() {
    var stored = Self.message(
      id: "m1", senderId: Self.aliceDid, timestamp: 1_000,
      content: "see https://www.nytimes.com/a/b?x=1 and https://other.org")
    stored.linkPreview = LinkPreview(
      url: "https://example.org/a", title: "Example", pageDescription: "A page", hasThumb: true)

    let card = previewOf(stored, isWhistle: true)

    #expect(card?.domainOnly == true)
    #expect(card?.host == "www.nytimes.com")
    #expect(card?.url == "https://www.nytimes.com/a/b?x=1")
    #expect(card?.title == "")
    #expect(card?.pageDescription == nil)
    #expect(card?.hasThumb == false)
    #expect(previewOf(stored, isWhistle: false)?.domainOnly != true)
    #expect(previewOf(stored, isWhistle: false)?.title == "Example")
    #expect(
      previewOf(
        Self.message(id: "m2", senderId: Self.aliceDid, timestamp: 1_000), isWhistle: true) == nil)
  }

  @Test("a bare domain in a whistle message gets a card that opens as https")
  func aBareDomainInAWhistleMessageGetsACardThatOpensAsHttps() {
    let card = previewOf(
      Self.message(
        id: "m1", senderId: Self.aliceDid, timestamp: 1_000, content: "try nytimes.com/x"),
      isWhistle: true)

    #expect(card?.host == "nytimes.com")
    #expect(card?.url == "https://nytimes.com/x")
  }

  @Test("a row is built with its card, whistle or not")
  func aRowIsBuiltWithItsCard() throws {
    var stored = Self.message(
      id: "m1", senderId: Self.aliceDid, timestamp: 1_000, content: "see https://example.org/a")
    stored.linkPreview = LinkPreview(url: "https://example.org/a", title: "Example")

    let chat = buildChatRows(messages: [stored], currentUserDid: Self.ownDid)
    let whistle = buildChatRows(messages: [stored], currentUserDid: Self.ownDid, isWhistle: true)

    #expect(try Self.row(chat, "m1").preview?.title == "Example")
    #expect(try Self.row(whistle, "m1").preview?.domainOnly == true)
  }

  // MARK: Disappearing messages and view once

  @Test("a message that carries a lifetime is timed, except in a whistle thread")
  func timedMessage() throws {
    let messages = [
      Self.message(id: "plain", senderId: Self.aliceDid, timestamp: Self.daysAgo3),
      Self.message(
        id: "timed", senderId: Self.aliceDid, timestamp: Self.daysAgo3 + 1, ttlSecs: 3_600),
    ]

    let rows = buildChatRows(messages: messages, currentUserDid: Self.ownDid)
    #expect(try Self.row(rows, "plain").timed == nil)
    #expect(try Self.row(rows, "timed").timed == 3_600)
    let whistle = buildChatRows(messages: messages, currentUserDid: Self.ownDid, isWhistle: true)
    #expect(try Self.row(whistle, "timed").timed == nil)
  }

  @Test("a message whose lifetime ended by the time the rows are built is left out")
  func expiredMessageLeftOut() {
    let messages = [
      Self.message(
        id: "gone", senderId: Self.aliceDid, timestamp: Self.daysAgo3, ttlSecs: 60,
        expiresAt: 5_000),
      Self.message(
        id: "running", senderId: Self.aliceDid, timestamp: Self.daysAgo3 + 1, ttlSecs: 60,
        expiresAt: 20_000),
      Self.message(
        id: "unstarted", senderId: Self.aliceDid, timestamp: Self.daysAgo3 + 2, ttlSecs: 60),
    ]

    #expect(
      Self.messageIds(
        buildChatRows(messages: messages, currentUserDid: Self.ownDid, hidingExpiredAt: 10_000))
        == ["unstarted", "running"])
    #expect(
      Self.messageIds(buildChatRows(messages: messages, currentUserDid: Self.ownDid))
        == ["unstarted", "running", "gone"])
  }

  @Test("a received view-once photo is a placeholder with its item to open and no tile")
  func viewOnceToOpen() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "once", senderId: Self.aliceDid, timestamp: Self.daysAgo3, type: .image,
          attachments: [Self.attachment(id: "item-1", index: 0, kind: .image, state: .available)],
          content: "", viewOnce: true)
      ],
      currentUserDid: Self.ownDid, canExport: true)

    let row = try Self.row(rows, "once")
    #expect(row.media == nil)
    #expect(row.viewOnce == ViewOnceUi(stage: .toOpen, attachmentId: "item-1"))
  }

  @Test("a received view-once photo is opened once it was viewed or its item is deleted")
  func viewOnceOpened() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "viewed", senderId: Self.aliceDid, timestamp: Self.daysAgo3, type: .image,
          attachments: [Self.attachment(id: "item-1", index: 0, kind: .image, state: .available)],
          content: "", viewOnce: true, viewedAt: 5),
        Self.message(
          id: "deleted", senderId: Self.aliceDid, timestamp: Self.daysAgo3 + 1, type: .image,
          content: "", viewOnce: true),
      ],
      currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "viewed").viewOnce == ViewOnceUi(stage: .opened, attachmentId: nil))
    #expect(
      try Self.row(rows, "deleted").viewOnce == ViewOnceUi(stage: .opened, attachmentId: nil))
  }

  @Test("our own view-once photo is sent, never opened")
  func viewOnceSent() throws {
    let rows = buildChatRows(
      messages: [
        Self.message(
          id: "mine", senderId: Self.ownDid, timestamp: Self.daysAgo3, type: .image,
          attachments: [Self.attachment(id: "item-1", index: 0, kind: .image, state: .available)],
          content: "", viewOnce: true, viewedAt: 5)
      ],
      currentUserDid: Self.ownDid)

    #expect(try Self.row(rows, "mine").viewOnce == ViewOnceUi(stage: .sent, attachmentId: nil))
    #expect(try Self.row(rows, "mine").media == nil)
  }

  static func messageIds(_ rows: [ChatRow]) -> [String] {
    rows.compactMap { if case .message(let row) = $0 { row.id } else { nil } }
  }

  static func row(_ rows: [ChatRow], _ id: String) throws -> ChatRow.MessageRow {
    let row = rows.lazy.compactMap { row -> ChatRow.MessageRow? in
      if case .message(let message) = row, message.id == id { message } else { nil }
    }.first
    return try #require(row)
  }

  static func message(
    id: String,
    senderId: String,
    timestamp: Int64,
    type: MessageType = .text,
    status: MessageStatus = .sent,
    attachments: [NyxDomain.Attachment] = [],
    content: String = "Message body",
    replyTo: ReplyTo? = nil,
    ttlSecs: Int? = nil,
    expiresAt: Int64? = nil,
    viewOnce: Bool = false,
    viewedAt: Int64? = nil,
    deletedAt: Int64? = nil
  ) -> Message {
    Message(
      id: id, conversationId: "conversation_1", senderId: senderId, content: content,
      timestamp: timestamp, status: status, type: type, attachments: attachments,
      replyTo: replyTo, deletedAt: deletedAt, ttlSecs: ttlSecs, expiresAt: expiresAt,
      viewOnce: viewOnce, viewedAt: viewedAt)
  }
}
