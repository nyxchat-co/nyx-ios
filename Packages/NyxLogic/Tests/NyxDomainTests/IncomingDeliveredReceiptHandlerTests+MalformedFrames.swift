import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// The tests of `IncomingDeliveredReceiptHandlerTests` on malformed frames; message id limits
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"); fixtures.
extension IncomingDeliveredReceiptHandlerTests {
  // MARK: Malformed frames

  @Test("should ignore a message that is not a delivered receipt")
  func notAReceipt() async throws {
    var json = JSONObject()
    json.put("id", "frame-1")
    json.put("type", "https://example.org/protocols/basic/1.0/message")
    json.put("from", Self.peerDid)
    json.put("body", "hello")

    try await handler.handleMessage(json.serialized() ?? "")

    #expect(messageRepository.calls.isEmpty)
  }

  @Test("should ignore a receipt whose body carries no ids array")
  func noIdsArray() async throws {
    var body = JSONObject()
    body.put("note", "oops")

    try await handler.handleMessage(frame(from: Self.peerDid, body: .object(body)))

    // The conversation is never even resolved.
    #expect(messageRepository.calls.isEmpty)
    #expect(logSink.messages(at: .debug) == ["Receipt with no usable ids ignored"])
  }

  @Test("should ignore a receipt whose body is not an object")
  func bodyNotAnObject() async throws {
    // A body that arrived as a plain string, which is what the WebSocket layer passes through when
    // the payload does not parse as JSON.
    try await handler.handleMessage(frame(from: Self.peerDid, body: .string("not-an-object")))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt with no sender DID")
  func noSender() async throws {
    var body = JSONObject()
    body.put("ids", JSONArray([Self.messageId]))

    try await handler.handleMessage(frame(from: nil, body: .object(body)))

    #expect(messageRepository.calls.isEmpty)
    #expect(logSink.messages(at: .debug) == ["Receipt with no sender DID ignored"])
  }

  @Test("should settle a frame that is not JSON at all, which no retry can read")
  func notJson() async throws {
    try await handler.handleMessage("this is not json")

    // No error reaches the WebSocket (the journal ACKs it) and nothing is written.
    #expect(markedDelivered.isEmpty)
    #expect(logSink.messages(at: .error).isEmpty)
    // Fixed text: the decoder's text quotes the frame
    #expect(logSink.messages(at: .debug) == ["Unreadable delivered receipt ignored"])
  }

  @Test("should rethrow a failure to apply a live receipt, with the held ids put back")
  func liveReceiptFails() async throws {
    // A database error may clear: the journal keeps the frame and runs it again
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId])
    givenAcceptedWhistle()
    messageRepository.stub { stubs in
      stubs.findMessage = { _, _ in throw TestFailure("database is locked for \(Self.threadDid)") }
    }

    await #expect(throws: TestFailure.self) {
      try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.otherMessageId]))
    }

    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
    let errors = logSink.messages(at: .error)
    #expect(errors == ["Exception while handling a delivered receipt: TestFailure"])
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("database is locked") })
  }

  @Test("should find our message by our own DID: an inbound row with the same id is not ours")
  func inboundRowWithTheSameIdIsNotOurs() async throws {
    givenDirectConversation()
    // The peer's own message carries the id the receipt names
    messages.set(
      Self.messageId, outboundMessage(.sent, senderId: Self.peerDid))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should move the row by its local id when the wire id is another")
  func movesTheRowByItsLocalId() async throws {
    givenDirectConversation()
    messages.set(
      Self.messageId,
      Message(
        id: "local-row-9", conversationId: Self.directConversationId, senderId: Self.ourDid,
        content: "hi", timestamp: 1, status: .sent, type: .text, wireId: Self.messageId))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered == ["local-row-9"])
  }

  @Test("should apply at most 256 ids from one receipt")
  func idCap() async throws {
    givenDirectConversation()
    let ids = (0..<300).map { "flood-id-\($0)" }

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: ids))

    // Only the first 256 are looked up at all.
    #expect(lookedUp == Array(ids.prefix(256)))
    #expect(!lookedUp.contains("flood-id-256"))
    #expect(!lookedUp.contains("flood-id-299"))
    #expect(
      logSink.messages(at: .debug).first
        == "Receipt carried more than 256 valid ids - applying the first 256")
  }

  @Test("should look a repeated id up only once")
  func repeatedId() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))

    try await handler.handleMessage(
      receipt(from: Self.peerDid, ids: [Self.messageId, Self.messageId, Self.messageId]))

    #expect(lookedUp == [Self.messageId])
    #expect(markedDelivered == [Self.messageId])
  }

  // MARK: Message id limits (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
  // whistle")

  @Test("should skip receipt ids outside section 2 and apply the rest")
  func skipsBadIds() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))
    let ids = [
      "", String(repeating: "a", count: 129), "has space", "\u{FC}mlaut", "nul\u{0000}",
      "del\u{007F}", Self.messageId,
    ]

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: ids))

    #expect(lookedUp == [Self.messageId])
    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should still apply valid ids that follow more than 256 invalid ones")
  func filterBeforeCap() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))
    let ids = (0..<300).map { "bad id \($0)" } + [Self.messageId]

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: ids))

    #expect(lookedUp == [Self.messageId])
    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should ignore a receipt whose ids all fall outside section 2")
  func allIdsBad() async throws {
    try await handler.handleMessage(
      receipt(from: Self.peerDid, ids: ["", "has space", "nul\u{0000}"]))

    // The receipt has no usable ids, so the conversation is never even resolved.
    #expect(messageRepository.calls.isEmpty)
  }

  @Test("should apply a receipt id of 128 printable ASCII characters")
  func longestId() async throws {
    givenDirectConversation()
    let longest = String(repeating: "~", count: 128)
    messages.set(longest, outboundMessage(.sent, id: longest))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [longest]))

    #expect(markedDelivered == [longest])
  }

  // MARK: Fixtures

  var markedDelivered: [String] {
    messageRepository.calls.compactMap { call in
      if case .markDelivered(let messageId) = call { messageId } else { nil }
    }
  }

  var lookedUp: [String] {
    messageRepository.calls.compactMap { call in
      if case .findMessage(_, let wireId) = call { wireId } else { nil }
    }
  }

  var recipientsDelivered: [FakeMessageRepository.Call] {
    messageRepository.calls.filter { call in
      if case .markRecipientDelivered = call { true } else { false }
    }
  }

  func givenDirectConversation() {
    conversationsByDid.set(Self.peerDid, directConversation())
  }

  /// A group member's group DID appears on no conversation's participants until the roster is
  /// known, so the group repository's member lookup is what resolves it.
  func givenGroupConversation() {
    groupIdsByMemberDid.set(Self.bobGroupDid, Self.groupId)
    conversationsById.set(Self.groupId, groupConversation())
    ourGroupDids.set(Self.groupId, Self.ourGroupDid)
  }

  func givenAcceptedWhistle() {
    conversationsByDid.set(Self.threadDid, whistleConversation(orgDid: Self.threadDid))
  }

  /// A receipt frame.
  func receipt(from: String, ids: [String], via: String? = nil) -> String {
    var body = JSONObject()
    body.put("ids", JSONArray(ids))
    return frame(from: from, body: .object(body), via: via)
  }

  func frame(from: String?, body: JSONValue, via: String? = nil) -> String {
    var json = JSONObject()
    json.put("id", "receipt-frame-1")
    json.put("type", Self.typeDelivered)
    if let from { json.put("from", from) }
    if let via { json.put("via", via) }
    json.put("to", JSONArray([Self.ourDid]))
    try? json.put("body", body)
    return json.serialized() ?? ""
  }

  func outboundMessage(
    _ status: MessageStatus,
    id: String = Self.messageId,
    conversationId: String = Self.directConversationId,
    senderId: String = Self.ourDid
  ) -> Message {
    Message(
      id: id, conversationId: conversationId, senderId: senderId, content: "hi",
      timestamp: 1_700_000_000_000, status: status, type: .text)
  }

  func groupMessage(_ status: MessageStatus, senderId: String = Self.ourGroupDid)
    -> Message
  {
    outboundMessage(status, conversationId: Self.groupId, senderId: senderId)
  }

  func whistleMessage(
    _ status: MessageStatus, id: String = Self.messageId, senderId: String = Self.whistleDid
  ) -> Message {
    outboundMessage(
      status, id: id, conversationId: Self.whistleConversationId, senderId: senderId)
  }

  func participant(
    _ did: String, _ name: String, role: ParticipantRole = .member, isCurrentUser: Bool
  )
    -> Participant
  {
    Participant(
      userId: did, displayName: name, avatarUrl: nil, role: role, joinedAt: 0,
      isCurrentUser: isCurrentUser)
  }

  func directConversation() -> Conversation {
    conversation(
      Self.directConversationId, .direct,
      participants: [
        participant(Self.ourDid, "Me", isCurrentUser: true),
        participant(Self.peerDid, "Bob", isCurrentUser: false),
      ])
  }

  func whistleConversation(orgDid: String) -> Conversation {
    conversation(
      Self.whistleConversationId, .whistle,
      participants: [
        participant(Self.whistleDid, "", isCurrentUser: true),
        participant(orgDid, "Demo News", isCurrentUser: false),
      ])
  }

  /// Every member is a participant here, which is why `isCurrentUser` is not what identifies our
  /// group DID: the member table is.
  func groupConversation() -> Conversation {
    conversation(
      Self.groupId, .group,
      participants: [
        participant(Self.ourGroupDid, "Me", role: .owner, isCurrentUser: true),
        participant(Self.bobGroupDid, "Bobo", isCurrentUser: false),
        participant(Self.carolGroupDid, "Caty", isCurrentUser: false),
      ])
  }

  func conversation(
    _ id: String, _ type: ConversationType, participants: [Participant]
  ) -> Conversation {
    Conversation(
      id: id, name: "Chat", participants: participants, lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: type, status: .active,
      avatarUrl: nil)
  }
}
