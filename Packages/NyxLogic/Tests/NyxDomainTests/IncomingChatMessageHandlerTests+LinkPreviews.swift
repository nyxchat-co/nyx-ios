import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// The tests of `IncomingChatMessageHandlerTests` on link previews; timers; helpers.
extension IncomingChatMessageHandlerTests {
  // MARK: Link previews

  static let previewUrl = "https://example.org/a"
  static let previewThumb = JavaBase64.encode([0xFF, 0xD8, 0xFF, 0xE0, 1, 2])

  func previewBody(
    text: String = "look \(previewUrl)", url: String = previewUrl, title: String = "Example"
  ) -> String {
    let preview =
      #"{"url":"\#(url)","title":"\#(title)","description":"A page","thumb":"\#(Self.previewThumb)"}"#
    return #"{"text":"\#(text)","link_preview":\#(preview)}"#
  }

  @Test("should store the link preview a direct chat message carries, next to its text")
  func linkPreviewInADirectChat() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: previewBody()))

    let stored = try savedMessage()
    #expect(stored.content == "look \(Self.previewUrl)")
    #expect(stored.linkPreview?.url == Self.previewUrl)
    #expect(stored.linkPreview?.title == "Example")
    #expect(stored.linkPreview?.pageDescription == "A page")
    #expect(stored.linkPreview?.thumb?.count == 6)
  }

  @Test("should store a group message's link preview too")
  func linkPreviewInAGroup() async throws {
    givenGroupMember()

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: previewBody()))

    #expect(try savedMessage().linkPreview?.url == Self.previewUrl)
  }

  @Test("should drop the link preview in a whistle thread and keep the text")
  func linkPreviewInAWhistleThread() async throws {
    givenDirect(Self.orgThreadDid, conversation(Self.whistleConversationId, .whistle))

    try await handler.handleMessage(chatMessage(from: Self.orgThreadDid, body: previewBody()))

    let stored = try savedMessage()
    #expect(stored.content == "look \(Self.previewUrl)")
    #expect(stored.linkPreview == nil)
  }

  @Test("should drop a link preview whose url is not in the text, and keep the text")
  func linkPreviewWhoseUrlIsNotInTheText() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))

    try await handler.handleMessage(
      chatMessage(from: Self.peerPairwiseDid, body: previewBody(text: "nothing to see")))

    let stored = try savedMessage()
    #expect(stored.content == "nothing to see")
    #expect(stored.linkPreview == nil)
  }

  @Test("should drop a link preview with a blank title")
  func linkPreviewWithABlankTitle() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))

    try await handler.handleMessage(
      chatMessage(from: Self.peerPairwiseDid, body: previewBody(title: "  ")))

    #expect(try savedMessage().linkPreview == nil)
  }

  @Test("should drop an http link preview")
  func httpLinkPreview() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let http = "http://example.org/a"

    try await handler.handleMessage(
      chatMessage(from: Self.peerPairwiseDid, body: previewBody(text: "look \(http)", url: http)))

    #expect(try savedMessage().linkPreview == nil)
  }

  @Test("should keep a reply and a preview together")
  func replyAndPreviewTogether() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body =
      #"{"text":"look \#(Self.previewUrl)","reply_to":{"id":"orig-1","from":"\#(Self.peerPairwiseDid)","kind":"text","text":"hm"},"link_preview":{"url":"\#(Self.previewUrl)","title":"Example"}}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    let stored = try savedMessage()
    #expect(stored.replyTo?.id == "orig-1")
    #expect(stored.linkPreview?.title == "Example")
  }

  // MARK: Timers

  @Test("should store a body that carries only a timer as its text, with the message's lifetime")
  func timerOnlyBody() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body = #"{"text":"hi","timer":{"secs":86400,"rev":3}}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == "hi")
    #expect(stored.ttlSecs == 86_400)
    #expect(stored.replyTo == nil)
  }

  @Test("should keep no lifetime for a timer that is switched off, and still store the text")
  func timerSwitchedOff() async throws {
    givenGroupMember()
    let body = #"{"text":"hi","timer":{"secs":0,"rev":4}}"#

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == "hi")
    #expect(stored.ttlSecs == nil)
  }

  @Test("should store the text and no lifetime when the timer cannot be read")
  func unreadableTimer() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body = #"{"text":"hi","timer":{"secs":"60","rev":1}}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == "hi")
    #expect(stored.ttlSecs == nil)
  }

  @Test("should ignore the timer in a whistle thread and keep the text")
  func timerInAWhistleThread() async throws {
    givenDirect(Self.orgThreadDid, conversation(Self.whistleConversationId, .whistle))
    let body = #"{"text":"hi","timer":{"secs":86400,"rev":3}}"#

    try await handler.handleMessage(chatMessage(from: Self.orgThreadDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == "hi")
    #expect(stored.ttlSecs == nil)
  }

  // MARK: Helpers

  func givenDirect(_ did: String, _ conversation: Conversation) {
    messageRepository.stub { stubs in
      stubs.findConversationByParticipantDid = { $0 == did ? conversation : nil }
    }
  }

  func givenStored(_ message: Message) {
    messageRepository.stub { stubs in
      stubs.findMessage = { sender, wireId in
        sender == message.wireSenderId && wireId == message.wireId ? message : nil
      }
    }
  }

  func givenGroupMember() {
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { $0 == Self.memberGroupDid ? Self.groupId : nil }
    }
    let group = conversation(Self.groupId, .group)
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == Self.groupId ? group : nil }
    }
  }

  var savedMessages: [Message] {
    messageRepository.calls.compactMap { call in
      if case .saveIncomingMessage(let message) = call { message } else { nil }
    }
  }

  /// The one message the handler handed to the repository.
  func savedMessage() throws -> Message {
    let saved = savedMessages
    try #require(saved.count == 1)
    return saved[0]
  }

  var receipts: [RecordingDeliveredReceiptQueue.Receipt] { receiptQueue.receipts }

  var groupLookups: [FakeGroupRepository.Call] {
    groupRepository.calls.filter { call in
      if case .findGroupIdByMemberDid = call { true } else { false }
    }
  }

  /// A chat frame.
  func chatMessage(
    from: String,
    body: String,
    id: String = Self.messageId,
    receivedAt: Int64? = nil,
    via: String? = nil
  ) -> String {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", Self.typeChatMessage)
    json.put("from", from)
    if let via { json.put("via", via) }
    if let receivedAt { json.put("received_at", receivedAt) }
    json.put("body", body)
    return json.serialized() ?? ""
  }

  /// A group protocol message reaching the chat handler.
  func groupMembersFrame() -> String {
    var json = JSONObject()
    json.put("id", Self.messageId)
    json.put("type", "https://didcomm.org/navia/1.0/group-members")
    json.put("from", Self.memberGroupDid)
    json.put("body", JSONObject())
    return json.serialized() ?? ""
  }

  func storedMessage(_ status: MessageStatus) -> Message {
    Message(
      id: Self.messageId, conversationId: Self.directConversationId, senderId: Self.peerPairwiseDid,
      content: "hi", timestamp: 1_000, status: status, type: .text)
  }

  func conversation(_ id: String, _ type: ConversationType) -> Conversation {
    Conversation(
      id: id, name: "Chat", participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: .active, avatarUrl: nil,
      orgId: type == .whistle ? "org_demo_news" : nil)
  }
}
