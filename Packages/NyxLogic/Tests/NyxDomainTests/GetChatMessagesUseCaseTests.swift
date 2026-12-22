import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetChatMessagesUseCase`: nyx-android's `GetChatMessagesUseCaseTest`, with the window's limit
/// that its use case takes, and the two reads that go with it.
@Suite(.timeLimit(.minutes(1)))
struct GetChatMessagesUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let useCase: GetChatMessagesUseCase

  init() {
    useCase = GetChatMessagesUseCase(messageRepository: messageRepository)
  }

  private func givenMessages(_ messagesByConversation: [String: [Message]]) {
    messageRepository.stub { stubs in
      stubs.getMessageWindow = { conversationId, _ in
        TestStreams.of(
          MessageWindow(messages: messagesByConversation[conversationId] ?? [], hasOlder: false))
      }
    }
  }

  private func createTestMessages(_ conversationId: String) -> [Message] {
    let currentTime = SystemClock().currentTimeMillis
    return [
      createTestMessage(conversationId, "First message", currentTime - 3_000, id: "msg_1"),
      createTestMessage(conversationId, "Second message", currentTime - 2_000, id: "msg_2"),
      createTestMessage(conversationId, "Latest message", currentTime - 1_000, id: "msg_3"),
    ]
  }

  private func createTestMessage(
    _ conversationId: String, _ content: String,
    _ timestamp: Int64 = SystemClock().currentTimeMillis, id: String = "msg_1"
  ) -> Message {
    Message(
      id: id, conversationId: conversationId, senderId: "user_123", content: content,
      timestamp: timestamp, status: .delivered, type: .text)
  }

  @Test("successful message retrieval returns messages for conversation")
  func returnsMessages() async throws {
    let conversationId = "conv_123"
    givenMessages([conversationId: createTestMessages(conversationId)])

    let result = try #require(
      try await first(useCase(conversationId: conversationId, limit: 200))
    ).messages

    #expect(result.count == 3)
    #expect(result.allSatisfy { $0.conversationId == conversationId })
    #expect(
      messageRepository.calls == [.getMessageWindow(conversationId: conversationId, limit: 200)])
  }

  @Test("empty conversation returns empty message list")
  func emptyConversation() async throws {
    let conversationId = "empty_conv"
    givenMessages([conversationId: []])

    let result = try #require(
      try await first(useCase(conversationId: conversationId, limit: 200))
    ).messages

    #expect(result.isEmpty)
    #expect(
      messageRepository.calls == [.getMessageWindow(conversationId: conversationId, limit: 200)])
  }

  @Test("messages are returned as Flow for real-time updates")
  func returnsStream() async throws {
    let conversationId = "conv_456"
    givenMessages([conversationId: createTestMessages(conversationId)])

    let messagesStream = useCase(conversationId: conversationId, limit: 200)
    let result = try #require(try await first(messagesStream)).messages

    #expect(result.count == 3)
    #expect(
      messageRepository.calls == [.getMessageWindow(conversationId: conversationId, limit: 200)])
  }

  @Test("different conversation IDs return different messages")
  func perConversation() async throws {
    givenMessages([
      "conv_001": [createTestMessage("conv_001", "Message 1")],
      "conv_002": [createTestMessage("conv_002", "Message 2")],
    ])

    let result1 = try #require(
      try await first(useCase(conversationId: "conv_001", limit: 200))
    ).messages
    let result2 = try #require(
      try await first(useCase(conversationId: "conv_002", limit: 200))
    ).messages

    #expect(result1.count == 1)
    #expect(result2.count == 1)
    #expect(result1[0].content == "Message 1")
    #expect(result2[0].content == "Message 2")
  }

  @Test("use case handles repository call correctly")
  func callsRepository() async throws {
    let conversationId = "test_conv"
    givenMessages([conversationId: createTestMessages(conversationId)])

    _ = try await first(useCase(conversationId: conversationId, limit: 200))

    #expect(
      messageRepository.calls == [.getMessageWindow(conversationId: conversationId, limit: 200)])
  }

  // MARK: Beyond GetChatMessagesUseCaseTest

  @Test("the limit reaches the repository, and a larger one is a new read")
  func limitReachesTheRepository() async throws {
    givenMessages(["conv_123": createTestMessages("conv_123")])

    _ = try await first(useCase(conversationId: "conv_123", limit: 200))
    _ = try await first(useCase(conversationId: "conv_123", limit: 400))

    #expect(
      messageRepository.calls == [
        .getMessageWindow(conversationId: "conv_123", limit: 200),
        .getMessageWindow(conversationId: "conv_123", limit: 400),
      ])
  }

  @Test("the holder of an attachment and a message's position come from the repository")
  func holderAndPosition() async throws {
    let holder = createTestMessage("conv_123", "Holder")
    messageRepository.stub {
      $0.getMessageHoldingAttachment = { _, _ in TestStreams.of(holder) }
      $0.positionOf = { _, messageId in messageId == "msg_1" ? 7 : nil }
    }

    let found = try #require(
      try await first(useCase.holdingAttachment(conversationId: "conv_123", attachmentId: "item")))

    #expect(found == holder)
    #expect(try await useCase.positionOf(conversationId: "conv_123", messageId: "msg_1") == 7)
    #expect(try await useCase.positionOf(conversationId: "conv_123", messageId: "gone") == nil)
    #expect(
      messageRepository.calls == [
        .getMessageHoldingAttachment(conversationId: "conv_123", attachmentId: "item"),
        .positionOf(conversationId: "conv_123", messageId: "msg_1"),
        .positionOf(conversationId: "conv_123", messageId: "gone"),
      ])
  }

  @Test("a page of the text a search reads comes from the repository, after the message given")
  func searchablePage() async throws {
    let page = [SearchableMessage(id: "m1", content: "hello", timestamp: 1_000)]
    messageRepository.stub {
      $0.getSearchablePage = { _, afterTimestamp, afterId, _ in
        afterTimestamp == Int64.min && afterId.isEmpty ? page : []
      }
    }

    let first = try await useCase.searchablePage(
      conversationId: "conv_123", afterTimestamp: .min, afterId: "", limit: 2_000)
    let next = try await useCase.searchablePage(
      conversationId: "conv_123", afterTimestamp: 1_000, afterId: "m1", limit: 2_000)

    #expect(first == page)
    #expect(next.isEmpty)
    #expect(
      messageRepository.calls == [
        .getSearchablePage(
          conversationId: "conv_123", afterTimestamp: .min, afterId: "", limit: 2_000),
        .getSearchablePage(
          conversationId: "conv_123", afterTimestamp: 1_000, afterId: "m1", limit: 2_000),
      ])
  }

  @Test(
    "the stored quoted originals among those asked, by sender and wire id, come from the repository"
  )
  func resolveQuoted() async throws {
    let alice = MessageRef(senderId: "did:alice", wireId: "m01")
    let bob = MessageRef(senderId: "did:bob", wireId: "m01")
    let gone = MessageRef(senderId: "did:alice", wireId: "gone")
    messageRepository.stub {
      $0.resolveQuoted = { _, refs in
        Dictionary(
          uniqueKeysWithValues: refs.filter { $0 != gone }.map { ($0, "local-\($0.senderId)") })
      }
    }

    let found = try await useCase.resolveQuoted(
      conversationId: "conv_123", refs: [alice, bob, gone])

    // The same wire id from two senders resolves to two rows
    #expect(found == [alice: "local-did:alice", bob: "local-did:bob"])
    #expect(
      messageRepository.calls == [
        .resolveQuoted(conversationId: "conv_123", refs: [alice, bob, gone])
      ])
  }
}
