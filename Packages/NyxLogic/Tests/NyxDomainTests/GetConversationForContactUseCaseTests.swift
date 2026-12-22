import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetConversationForContactUseCase`: nyx-android's `GetConversationForContactUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct GetConversationForContactUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let useCase: GetConversationForContactUseCase

  init() {
    useCase = GetConversationForContactUseCase(messageRepository: messageRepository)
  }

  private func givenLookup(_ answer: @escaping @Sendable (String) async throws -> Conversation?) {
    messageRepository.stub { stubs in stubs.findConversationByParticipantDid = answer }
  }

  private func conversation(_ id: String) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: "did:example:alice", displayName: "Alice", avatarUrl: nil, role: .member,
          joinedAt: 0, isCurrentUser: false)
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
      type: .direct, status: .active, avatarUrl: nil)
  }

  @Test("should return the conversation the contact participates in")
  func found() async throws {
    let conversation = conversation("conversation-1")
    givenLookup { $0 == "did:example:alice" ? conversation : nil }

    let result = try await useCase("did:example:alice")

    #expect(result == conversation)
  }

  @Test("should return null without touching the repository when the id is blank")
  func blankId() async throws {
    let result = try await useCase("   ")

    #expect(result == nil)
    #expect(messageRepository.calls.isEmpty)
  }

  @Test("should return null when the contact has no conversation")
  func noConversation() async throws {
    // The conversation went away between the list being built and the tap landing.
    givenLookup { _ in nil }

    let result = try await useCase("did:example:ghost")

    #expect(result == nil)
  }

  @Test("should return null rather than throwing when the lookup fails")
  func lookupFails() async throws {
    givenLookup { _ in throw TestFailure("database is locked") }

    // The caller treats nil as "nothing to open", so a failure must not crash the tap.
    let result = try await useCase("did:example:alice")

    #expect(result == nil)
  }
}
