import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `SendMessageUseCase`: nyx-android's `SendMessageUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct SendMessageUseCaseTests {
  private static let conversationId = "conv_whistle"

  private let messageRepository = FakeMessageRepository()
  private let useCase: SendMessageUseCase

  init() {
    useCase = SendMessageUseCase(
      messageRepository: messageRepository)
  }

  private var sentMessages: [Message] {
    messageRepository.calls.compactMap { call in
      if case .sendMessage(let message) = call { message } else { nil }
    }
  }

  /// The one message handed to the repository.
  private func sentMessage() throws -> Message {
    let sent = sentMessages
    try #require(sent.count == 1)
    return sent[0]
  }

  private var conversationLookups: Int {
    messageRepository.calls.filter { call in
      if case .getConversationById = call { true } else { false }
    }.count
  }

  private func givenConversation(_ type: ConversationType) {
    let conversation = Conversation(
      id: Self.conversationId, name: nil, participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: type, status: .active,
      avatarUrl: nil)
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == Self.conversationId ? conversation : nil }
    }
  }

  private func createTestMessage(_ params: SendMessageParams) -> Message {
    Message(
      id: "msg_test_1", conversationId: params.conversationId, senderId: params.senderId,
      content: params.content, timestamp: SystemClock().currentTimeMillis, status: .sent,
      type: .text)
  }

  private func givenSent(_ params: SendMessageParams) {
    let message = createTestMessage(params)
    messageRepository.stub { stubs in stubs.sendMessage = { _ in message } }
  }

  /// Expects `params` to be refused with a validation error before anything is stored or sent.
  private func expectRefused(_ params: SendMessageParams) async {
    await #expect {
      _ = try await useCase(params)
    } throws: { error in
      (error as? AppError)?.kind == .validationError
    }
    #expect(sentMessages.isEmpty)
  }

  @Test("successful message sending creates and returns message")
  func returnsSent() async throws {
    let params = SendMessageParams(
      conversationId: "conv_123", content: "Hello world!", senderId: "user_456")
    let expected = createTestMessage(params)
    messageRepository.stub { stubs in stubs.sendMessage = { _ in expected } }

    let result = try await useCase(params)

    #expect(result == expected, "Should return sent message")
    #expect(sentMessages.count == 1)
  }

  @Test("goes on storing and sending when the caller is cancelled")
  func sendSurvivesTheCaller() async throws {
    let gate = TestGate()
    let finished = OSAllocatedUnfairLock(initialState: false)
    messageRepository.stub { stubs in
      stubs.sendMessage = { message in
        try await gate.wait()
        finished.withLock { $0 = true }
        return message
      }
    }
    let params = SendMessageParams(
      conversationId: "conv_123", content: "Hello world!", senderId: "user_456")
    let caller = Task { try await useCase(params) }
    #expect(await waitUntil { sentMessages.count == 1 })

    caller.cancel()
    gate.open()

    #expect(await waitUntil { finished.withLock { $0 } })
    #expect(sentMessages.count == 1)
  }

  @Test("a reply is stored with what it quotes")
  func replyIsStoredWithItsQuote() async throws {
    let quote = ReplyTo(id: "orig", senderId: "did:key:zBob", kind: .text, text: "lunch?")
    let params = SendMessageParams(
      conversationId: "conv_1", content: "yes", senderId: "user_1", replyTo: quote)
    givenSent(params)

    _ = try await useCase(params)

    #expect(try sentMessage().replyTo == quote)
  }

  @Test("a link preview is sent with a direct message and dropped in a whistle thread")
  func linkPreviewIsSentInAChatAndDroppedInAWhistle() async throws {
    let preview = LinkPreview(url: "https://example.org/a", title: "Example")
    messageRepository.stub { stubs in stubs.sendMessage = { $0 } }

    givenConversation(.direct)
    _ = try await useCase(
      SendMessageParams(
        conversationId: Self.conversationId, content: "see https://example.org/a",
        senderId: "did:peer:self", linkPreview: preview))
    givenConversation(.whistle)
    _ = try await useCase(
      SendMessageParams(
        conversationId: Self.conversationId, content: "see https://example.org/a",
        senderId: "did:peer:self", linkPreview: preview))

    let sent = sentMessages
    #expect(sent.count == 2)
    #expect(sent.first?.linkPreview == preview)
    #expect(sent.last?.linkPreview == nil)
  }

  @Test("mentions are kept in a group as far as they hold for the text, and nowhere else")
  func mentionsAreKeptInAGroupOnly() async throws {
    let named = Mention(start: 3, len: 4, did: "did:key:zB")
    let broken = Mention(start: 0, len: 4, did: "did:key:zB")
    messageRepository.stub { stubs in stubs.sendMessage = { $0 } }

    for (kind, mentions) in [
      (ConversationType.group, [named]), (.group, [broken]), (.direct, [named]),
    ] {
      givenConversation(kind)
      _ = try await useCase(
        SendMessageParams(
          conversationId: Self.conversationId, content: "hi @Bob", senderId: "did:peer:self",
          mentions: mentions))
    }

    #expect(sentMessages.map(\.mentions) == [[named], [], []])
  }

  @Test("the conversation is looked up for a preview only")
  func theConversationIsLookedUpForAPreviewOnly() async throws {
    let before = conversationLookups
    let params = SendMessageParams(
      conversationId: Self.conversationId, content: "plain", senderId: "did:peer:self")
    givenSent(params)

    _ = try await useCase(params)

    #expect(conversationLookups == before)
  }

  @Test("message created with correct parameters")
  func createdMessage() async throws {
    let params = SendMessageParams(
      conversationId: "conv_789", content: "Test message content", senderId: "user_123")
    givenSent(params)

    _ = try await useCase(params)

    let captured = try sentMessage()
    #expect(captured.conversationId == params.conversationId)
    #expect(captured.content == params.content)
    #expect(captured.senderId == params.senderId)
    #expect(captured.type == .text)
    #expect(captured.status == .sending)
    #expect(!captured.id.isEmpty)
    #expect(captured.timestamp > 0)
  }

  @Test("empty message content is handled correctly")
  func emptyContent() async throws {
    let params = SendMessageParams(
      conversationId: "conv_empty", content: "", senderId: "user_empty")
    givenSent(params)

    _ = try await useCase(params)

    #expect(try sentMessage().content == "")
  }

  @Test("whitespace-only message content is preserved")
  func whitespaceContent() async throws {
    let params = SendMessageParams(
      conversationId: "conv_whitespace", content: "   \n  \t  ", senderId: "user_whitespace")
    givenSent(params)

    _ = try await useCase(params)

    // Whitespace preserved: trimming happens at the UI layer.
    #expect(try sentMessage().content == params.content)
  }

  @Test("long message content is handled correctly")
  func longContent() async throws {
    let longContent = String(
      repeating: "This is a very long message content that exceeds normal length ", count: 50)
    let params = SendMessageParams(
      conversationId: "conv_long", content: longContent, senderId: "user_long")
    givenSent(params)

    _ = try await useCase(params)

    #expect(try sentMessage().content == longContent)
  }

  @Test("special characters in message content are preserved")
  func specialCharacters() async throws {
    let specialContent =
      "Hello! \u{1F600} How are you? \u{1F31F} #hashtag @mention www.example.com"
    let params = SendMessageParams(
      conversationId: "conv_special", content: specialContent, senderId: "user_special")
    givenSent(params)

    _ = try await useCase(params)

    #expect(try sentMessage().content == specialContent)
  }

  @Test("repository error is propagated correctly")
  func repositoryError() async throws {
    let params = SendMessageParams(
      conversationId: "conv_error", content: "Error message", senderId: "user_error")
    messageRepository.stub { stubs in
      stubs.sendMessage = { _ in throw TestFailure("Network error") }
    }

    await #expect(throws: TestFailure("Network error")) { _ = try await useCase(params) }
  }

  // MARK: Whistle thread limit (docs/protocols/whistles.md, "Messages, receipts and the ratchet")

  @Test("a whistle message over 16 000 characters is refused before the repository")
  func whistleOverLimit() async {
    givenConversation(.whistle)
    let params = SendMessageParams(
      conversationId: Self.conversationId,
      content: String(repeating: "x", count: MessageText.maxWhistleTextLength + 1),
      senderId: "did:peer:self")

    // The gateway would ACK and drop it with no receipt, so it never leaves.
    await expectRefused(params)
  }

  @Test("a whistle message of 16 000 characters plus U+0000 is sent")
  func whistleWithNul() async throws {
    // U+0000 is removed when the body is packed, so it takes no room on the wire.
    givenConversation(.whistle)
    let content = String(repeating: "x", count: MessageText.maxWhistleTextLength) + "\u{0000}"
    let params = SendMessageParams(
      conversationId: Self.conversationId, content: content, senderId: "did:peer:self")
    givenSent(params)

    _ = try await useCase(params)

    // The row keeps what was typed.
    #expect(try sentMessage().content == content)
  }

  @Test("a direct message over 16 000 characters is not held to the whistle limit")
  func directOverWhistleLimit() async throws {
    givenConversation(.direct)
    let params = SendMessageParams(
      conversationId: Self.conversationId,
      content: String(repeating: "x", count: MessageText.maxWhistleTextLength + 1),
      senderId: "did:peer:self")
    givenSent(params)

    _ = try await useCase(params)

    #expect(sentMessages.count == 1)
  }

  // MARK: Chat text budget (docs/protocols/attachments.md, "Limits")

  @Test("should refuse a direct message over the chat budget before the repository")
  func directOverBudget() async {
    // Its frames would be over the app's frame budget.
    givenConversation(.direct)
    let params = SendMessageParams(
      conversationId: Self.conversationId,
      content: String(repeating: "x", count: MessageText.maxChatTextBytes + 1),
      senderId: "did:peer:self")

    // Nothing is stored or sent, and no conversation is looked up.
    await expectRefused(params)
    #expect(conversationLookups == 0)
  }

  @Test("should refuse a group message over the chat budget before the repository")
  func groupOverBudget() async {
    givenConversation(.group)
    let params = SendMessageParams(
      conversationId: Self.conversationId,
      content: String(repeating: "x", count: MessageText.maxChatTextBytes + 1),
      senderId: "did:peer:self")

    await expectRefused(params)
  }

  @Test("should send a direct message exactly at the chat budget")
  func directAtBudget() async throws {
    givenConversation(.direct)
    let content = String(repeating: "x", count: MessageText.maxChatTextBytes)
    let params = SendMessageParams(
      conversationId: Self.conversationId, content: content, senderId: "did:peer:self")
    givenSent(params)

    _ = try await useCase(params)

    #expect(try sentMessage().content == content)
  }

  @Test("should refuse a message of newlines that fits by characters but not by bytes")
  func newlinesOverBudget() async {
    // Each newline leaves as the two bytes \n.
    givenConversation(.direct)
    let content = String(repeating: "\n", count: MessageText.maxChatTextBytes / 2 + 1)
    let params = SendMessageParams(
      conversationId: Self.conversationId, content: content, senderId: "did:peer:self")

    await expectRefused(params)
  }

  @Test("a message within the limit is sent without looking the conversation up")
  func noLookupWithinLimit() async throws {
    let params = SendMessageParams(
      conversationId: Self.conversationId, content: "Hello", senderId: "did:peer:self")
    givenSent(params)

    _ = try await useCase(params)

    // An ordinary send costs no extra read.
    #expect(conversationLookups == 0)
    #expect(sentMessages.count == 1)
  }
}
