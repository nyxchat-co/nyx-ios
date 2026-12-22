import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `StartChatWithSelectedContactsUseCase`: nyx-android's `StartChatWithSelectedContactsUseCaseTest`.
///
/// Building a conversation out of the selection would address our own participant by `User.id`
/// and the peer by the contact id, neither of which is a DID. Nothing in such a conversation could
/// be packed, and a multi-select would produce a GROUP row with no group DID that fails on every
/// send while eating the outbox retry budget. These tests pin the alternative: reopen the real
/// conversation, or refuse.
@Suite(.timeLimit(.minutes(1)))
struct StartChatWithSelectedContactsUseCaseTests {
  private static let conversationId = "conversation-uuid-1"
  private static let peerDid = "did:key:zBobPairwise000000000"
  private static let ourDid = "did:key:zOurPairwise000000000"

  private let contactRepository = FakeContactRepository()
  private let messageRepository = FakeMessageRepository()
  private let useCase: StartChatWithSelectedContactsUseCase

  init() {
    useCase = StartChatWithSelectedContactsUseCase(
      contactRepository: contactRepository, messageRepository: messageRepository)
  }

  private func givenSelected(_ contacts: [Contact]) {
    contactRepository.stub { stubs in stubs.getSelectedContacts = { contacts } }
  }

  private func givenConversation(_ conversation: Conversation?) {
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == Self.conversationId ? conversation : nil }
    }
  }

  private var conversationsCreated: Bool {
    messageRepository.calls.contains { call in
      if case .createConversation = call { true } else { false }
    }
  }

  private func contact(id: String = Self.conversationId) -> Contact {
    Contact(id: id, displayName: "Bob", avatarUrl: nil, isSelected: true)
  }

  private func conversation(status: ConversationStatus = .active) -> Conversation {
    Conversation(
      id: Self.conversationId, name: nil,
      participants: [
        participant(Self.ourDid, "Alice", isCurrentUser: true),
        participant(Self.peerDid, "Bob", isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
      type: .direct, status: status, avatarUrl: nil)
  }

  private func participant(_ did: String, _ name: String, isCurrentUser: Bool) -> Participant {
    Participant(
      userId: did, displayName: name, avatarUrl: nil, role: .member, joinedAt: 0,
      isCurrentUser: isCurrentUser)
  }

  @Test("should reopen the conversation the contact came from")
  func reopens() async throws {
    givenSelected([contact()])
    givenConversation(conversation())

    let result = try await useCase()

    // The pairwise DIDs both devices speak over live on this conversation; a fresh one would be
    // addressed to nobody.
    #expect(result == Self.conversationId)
    #expect(contactRepository.calls.contains(.clearSelections))
    #expect(!conversationsCreated)
  }

  @Test("should refuse when nothing is selected")
  func nothingSelected() async {
    givenSelected([])

    await #expect(throws: StartChatWithSelectedContactsUseCase.Refusal.noContactsSelected) {
      _ = try await useCase()
    }
    #expect(!conversationsCreated)
  }

  @Test("should refuse a multi-select instead of building a group that cannot send")
  func multiSelect() async {
    givenSelected([contact(), contact(id: "conversation-uuid-2")])

    // A group needs a group DID and invited members; half-building one here produced a chat where
    // every send failed and burned a retry budget doing it.
    await #expect(throws: StartChatWithSelectedContactsUseCase.Refusal.groupChatsNeedTheGroupFlow) {
      _ = try await useCase()
    }
    #expect(!conversationsCreated)
    #expect(!contactRepository.calls.contains(.clearSelections))
  }

  @Test("should refuse a contact whose conversation is gone")
  func conversationGone() async {
    givenSelected([contact()])
    givenConversation(nil)

    await #expect(throws: StartChatWithSelectedContactsUseCase.Refusal.noConversationForContact) {
      _ = try await useCase()
    }
    #expect(!conversationsCreated)
  }

  @Test("should refuse a contact whose connection is still pending")
  func pending() async {
    // The other side has not accepted, so nothing can be delivered yet.
    givenSelected([contact()])
    givenConversation(conversation(status: .pending))

    await #expect(throws: StartChatWithSelectedContactsUseCase.Refusal.connectionNotActive) {
      _ = try await useCase()
    }
  }
}
