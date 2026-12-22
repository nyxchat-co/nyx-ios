import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetConversationByIdUseCase`: nyx-android's `GetConversationByIdUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct GetConversationByIdUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let useCase: GetConversationByIdUseCase

  init() {
    useCase = GetConversationByIdUseCase(messageRepository: messageRepository)
  }

  private func givenConversations(_ conversations: [Conversation]) {
    messageRepository.stub { stubs in
      stubs.getConversationsIncludingHidden = { TestStreams.of(conversations) }
    }
  }

  private func createTestConversations() -> [Conversation] {
    [
      createDirectConversation("conv_123"), createGroupConversation("conv_456"),
      createDirectConversation("conv_789"),
    ]
  }

  private func participant(_ id: String, _ name: String, _ isCurrentUser: Bool) -> Participant {
    Participant(
      userId: id, displayName: name, avatarUrl: nil, role: isCurrentUser ? .owner : .member,
      joinedAt: SystemClock().currentTimeMillis - 86_400_000, isCurrentUser: isCurrentUser)
  }

  private func message(_ conversationId: String, _ content: String) -> Message {
    Message(
      id: "msg_1", conversationId: conversationId, senderId: "current", content: content,
      timestamp: SystemClock().currentTimeMillis, status: .delivered, type: .text)
  }

  private func createDirectConversation(_ id: String) -> Conversation {
    let now = SystemClock().currentTimeMillis
    return Conversation(
      id: id, name: nil,
      participants: [
        participant("current", "Current User", true), participant("other", "Other User", false),
      ],
      lastMessage: message(id, "Hello!"), unreadCount: 0, isPinned: false,
      createdAt: now - 86_400_000, updatedAt: now, type: .direct, status: .active, avatarUrl: nil)
  }

  private func createGroupConversation(_ id: String) -> Conversation {
    let now = SystemClock().currentTimeMillis
    return Conversation(
      id: id, name: "Test Group",
      participants: [
        participant("current", "Current User", true), participant("user1", "User 1", false),
        participant("user2", "User 2", false),
      ],
      lastMessage: message(id, "Group message"), unreadCount: 1, isPinned: false,
      createdAt: now - 86_400_000, updatedAt: now, type: .group, status: .active, avatarUrl: nil)
  }

  @Test("successful conversation retrieval returns correct conversation")
  func findsConversation() async throws {
    givenConversations(createTestConversations())

    let result = try await first(useCase("conv_123")) ?? nil

    #expect(result?.id == "conv_123")
    #expect(messageRepository.calls == [.getConversationsIncludingHidden])
  }

  @Test("non-existent conversation ID returns null")
  func missingConversation() async throws {
    givenConversations(createTestConversations())

    let emitted = try #require(try await first(useCase("non_existent_conv")))

    #expect(emitted == nil)
    #expect(messageRepository.calls == [.getConversationsIncludingHidden])
  }

  @Test("a hidden conversation resolves too, whatever its flag")
  func hiddenConversation() async throws {
    var hidden = createDirectConversation("conv_hidden")
    hidden.isHidden = true
    givenConversations([createDirectConversation("conv_123"), hidden])

    let result = try await first(useCase("conv_hidden")) ?? nil

    #expect(result?.id == "conv_hidden")
    #expect(result?.isHidden == true)
    // Never the stream that leaves hidden rows out
    #expect(messageRepository.calls == [.getConversationsIncludingHidden])
  }

  @Test("empty conversation list returns null")
  func emptyList() async throws {
    givenConversations([])

    let emitted = try #require(try await first(useCase("any_conv")))

    #expect(emitted == nil)
    #expect(messageRepository.calls == [.getConversationsIncludingHidden])
  }

  @Test("conversation search works with different conversation types")
  func differentTypes() async throws {
    givenConversations([
      createDirectConversation("conv_direct"), createGroupConversation("conv_group"),
    ])

    let directResult = try await first(useCase("conv_direct")) ?? nil
    let groupResult = try await first(useCase("conv_group")) ?? nil

    #expect(directResult?.type == .direct)
    #expect(groupResult?.type == .group)
  }

  @Test("use case returns Flow for real-time updates")
  func returnsStream() async throws {
    givenConversations(createTestConversations())

    let conversationStream = useCase("conv_456")
    let result = try await first(conversationStream) ?? nil

    #expect(result?.id == "conv_456")
  }

  @Test("case sensitive ID matching works correctly")
  func caseSensitive() async throws {
    let targetId = "Conv_CaseSensitive"
    givenConversations([
      createDirectConversation("conv_casesensitive"), createDirectConversation(targetId),
    ])

    let result = try await first(useCase(targetId)) ?? nil

    #expect(result?.id == targetId)
  }

  @Test("repository is called exactly once per invocation")
  func callsOnce() async throws {
    givenConversations(createTestConversations())

    _ = try await first(useCase("conv_123"))

    #expect(messageRepository.calls == [.getConversationsIncludingHidden])
  }

  @Test("should match an id by its code units, as Kotlin's == does")
  func codeUnitMatch() async throws {
    // The same text to Swift's canonical equivalence, two ids to Kotlin.
    givenConversations([createDirectConversation("conv_e\u{301}")])

    let emitted = try #require(try await first(useCase("conv_\u{E9}")))

    #expect(emitted == nil)
  }
}
