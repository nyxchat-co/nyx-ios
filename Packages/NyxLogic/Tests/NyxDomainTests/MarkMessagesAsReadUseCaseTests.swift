import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `MarkMessagesAsReadUseCase`: nyx-android's use case, which has no test of its own there; its
/// two routes are pinned here.
@Suite(.timeLimit(.minutes(1)))
struct MarkMessagesAsReadUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let useCase: MarkMessagesAsReadUseCase

  init() {
    useCase = MarkMessagesAsReadUseCase(messageRepository: messageRepository)
  }

  @Test("the messages it is given are marked read, and nothing else")
  func marksTheGivenMessages() async throws {
    try await useCase(MarkMessagesAsReadParams(conversationId: "conv", messageIds: ["a", "b"]))

    #expect(
      messageRepository.calls == [
        .markMessagesAsRead(conversationId: "conv", messageIds: ["a", "b"])
      ]
    )
  }

  @Test("the whole conversation is marked read, whatever ids come with it")
  func marksTheWholeConversation() async throws {
    try await useCase(
      MarkMessagesAsReadParams(conversationId: "conv", messageIds: ["a"], wholeConversation: true))

    #expect(messageRepository.calls == [.markConversationAsRead(conversationId: "conv")])
  }

  @Test("a whole-conversation mark with no ids still reaches the repository")
  func wholeConversationWithNoIds() async throws {
    try await useCase(
      MarkMessagesAsReadParams(conversationId: "conv", messageIds: [], wholeConversation: true))

    #expect(messageRepository.calls == [.markConversationAsRead(conversationId: "conv")])
  }
}
