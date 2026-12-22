import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `CreateConversationUseCase`: nyx-android's `CreateConversationUseCaseTest`. A failure to write
/// the conversation is reported as a failed `Result`, and the caller's cancellation propagates
/// instead.
@Suite(.timeLimit(.minutes(1)))
struct CreateConversationUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let useCase: CreateConversationUseCase
  private let conversation = Conversation(
    id: "conversation-1", name: nil, participants: [], lastMessage: nil, unreadCount: 0,
    isPinned: false, createdAt: 0, updatedAt: 0, type: .direct, status: .pending,
    avatarUrl: nil)

  init() {
    useCase = CreateConversationUseCase(messageRepository: messageRepository)
  }

  @Test("should rethrow the caller's cancellation instead of reporting a failure")
  func rethrowsCancellation() async {
    // The scan screen closes while the PENDING conversation is being written.
    messageRepository.stub { stubs in stubs.createConversation = { _ in throw CancellationError() }
    }

    // The caller stops rather than carrying on with a failed result.
    await #expect(throws: CancellationError.self) { _ = try await useCase(conversation) }
  }

  @Test("should report a failed write as a failed result")
  func failedWrite() async throws {
    messageRepository.stub { stubs in
      stubs.createConversation = { _ in throw TestFailure("db unavailable") }
    }

    let result = try await useCase(conversation)

    #expect(throws: TestFailure("db unavailable")) { try result.get() }
  }

  @Test("should return the created conversation")
  func created() async throws {
    messageRepository.stub { stubs in stubs.createConversation = { $0 } }

    let result = try await useCase(conversation)

    #expect(try result.get() == conversation)
  }
}
