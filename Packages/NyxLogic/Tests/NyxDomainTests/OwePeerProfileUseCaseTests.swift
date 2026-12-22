import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// Where our name is owed to a peer: `OwePeerProfileUseCase`, and the two other places that call
/// it, a chat accepted from the prompt and a contact unblocked.
@Suite(.timeLimit(.minutes(1)))
struct OwePeerProfileUseCaseTests {
  private let outbox = FakeControlOutboxRepository()
  private let messages = FakeMessageRepository()
  private let invites = FakeInviteRepository()

  private var owe: OwePeerProfileUseCase {
    OwePeerProfileUseCase(
      controlOutbox: outbox, flush: FlushControlOutboxUseCase(repository: outbox))
  }

  private var owed: [FakeControlOutboxRepository.Call] { outbox.calls.filter { $0 != .flush } }

  @Test("owes the chat, then flushes on a task of its own")
  func owesTheChat() async {
    await owe("c1", handshake: true)

    #expect(owed == [.owePeerProfile(conversationId: "c1", handshake: true)])
    #expect(await waitUntil { outbox.flushCount == 1 })
  }

  @Test("a failure to owe is not the chat's failure, and nothing is flushed")
  func failureIsSwallowed() async {
    struct Broken: Error {}
    outbox.stub { $0.owePeerProfile = { _ in throw Broken() } }

    await owe("c1", handshake: true)

    #expect(owed == [.owePeerProfile(conversationId: "c1", handshake: true)])
    #expect(outbox.flushCount == 0)
  }

  @Test("an accepted invitation owes our name once the chat is active, and a refused one does not")
  func acceptedInvitation() async throws {
    let useCase = AcceptInvitationUseCase(
      inviteRepository: invites,
      owePeerProfile: owe)
    let request = AcceptInvitationRequest(
      inviteId: "invite-1", senderDid: "did:peer:2.EzPeer", senderName: "Peer",
      receiverDid: "did:peer:2.EzMe")

    invites.stub { $0.acceptInvitation = { _ in .rejected(reason: .expired) } }
    _ = try await useCase(request)
    #expect(owed.isEmpty)

    invites.stub { $0.acceptInvitation = { _ in .success(conversationId: "c1") } }
    _ = try await useCase(request)
    #expect(owed == [.owePeerProfile(conversationId: "c1", handshake: true)])
  }

  @Test("an unblocked contact is owed our name again, a blocked one is not")
  func unblock() async throws {
    let useCase = SetConversationBlockedUseCase(messageRepository: messages, owePeerProfile: owe)

    _ = try await useCase(conversationId: "c1", blocked: true)
    #expect(owed.isEmpty)

    _ = try await useCase(conversationId: "c1", blocked: false)
    #expect(owed == [.owePeerProfile(conversationId: "c1", handshake: false)])
  }
}
