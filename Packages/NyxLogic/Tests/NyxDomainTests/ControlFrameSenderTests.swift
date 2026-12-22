import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ControlFrameSender` against nyx-android's `ControlFrameSender`: the proven sender of a control
/// frame resolves to a direct or group conversation and our DID in it, or to nothing.
@Suite(.timeLimit(.minutes(1)))
struct ControlFrameSenderTests {
  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let conversationsByDid = StubTable<Conversation?>()
  private let conversationsById = StubTable<Conversation?>()
  private let groupIdsByMember = StubTable<String?>()
  private let ourGroupDids = StubTable<String?>()
  private let sender: ControlFrameSender

  init() {
    let conversationsByDid = conversationsByDid
    let conversationsById = conversationsById
    let groupIdsByMember = groupIdsByMember
    let ourGroupDids = ourGroupDids
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { conversationsByDid.answer($0) ?? nil }
      stubs.getConversationById = { conversationsById.answer($0) ?? nil }
    }
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { groupIdsByMember.answer($0) ?? nil }
      stubs.getOurGroupDid = { ourGroupDids.answer($0) ?? nil }
    }
    sender = ControlFrameSender(messageRepository: messages, groupRepository: groups)
  }

  @Test("should resolve a contact's pairwise DID to its direct conversation and our DID in it")
  func direct() async throws {
    conversationsByDid.set(
      "did:peer", conversation("c1", .direct, our: "did:ours", peer: "did:peer"))

    let resolved = try #require(try await sender.resolve("did:peer"))

    #expect(resolved.conversation.id == "c1")
    #expect(resolved.ourDid == "did:ours")
    #expect(resolved.description == "Resolved(type=direct)")
    // a pairwise DID is not looked up as a group member
    #expect(groups.calls.isEmpty)
  }

  @Test("should resolve a member's group DID through the member table and our group DID")
  func groupMember() async throws {
    conversationsByDid.set("did:member", nil)
    groupIdsByMember.set("did:member", "g1")
    conversationsById.set("g1", conversation("g1", .group, our: "did:ours", peer: "did:member"))
    ourGroupDids.set("g1", "did:our-group")

    let resolved = try #require(try await sender.resolve("did:member"))

    #expect(resolved.conversation.id == "g1")
    #expect(resolved.ourDid == "did:our-group")
  }

  @Test("should resolve nothing for a whistle thread, an unknown DID or our own DID")
  func refusals() async throws {
    conversationsByDid.set(
      "did:thread", conversation("w1", .whistle, our: "did:ours", peer: "did:thread"))
    conversationsByDid.set("did:unknown", nil)
    groupIdsByMember.set("did:unknown", nil)
    // a peer DID that is the same as ours in the conversation
    conversationsByDid.set(
      "did:ours", conversation("c1", .direct, our: "did:ours", peer: "did:peer"))
    // a group whose member table has no DID of ours
    conversationsByDid.set("did:left", nil)
    groupIdsByMember.set("did:left", "g2")
    conversationsById.set("g2", conversation("g2", .group, our: "did:ours", peer: "did:left"))
    ourGroupDids.set("g2", nil)

    #expect(try await sender.resolve("did:thread") == nil)
    #expect(try await sender.resolve("did:unknown") == nil)
    #expect(try await sender.resolve("did:ours") == nil)
    #expect(try await sender.resolve("did:left") == nil)
  }

  @Test("should compare DIDs by their code units, not their canonical equivalence")
  func comparesCodeUnits() async throws {
    // "é" written as one scalar, and as "e" with a combining acute: equal in Swift, different
    // strings to Kotlin
    let composed = "did:peer:\u{E9}"
    let decomposed = "did:peer:e\u{301}"
    conversationsByDid.set(composed, conversation("c1", .direct, our: decomposed, peer: composed))

    #expect(try await sender.resolve(composed) != nil)
  }

  private func conversation(
    _ id: String, _ type: ConversationType, our: String, peer: String
  ) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: our, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: peer, displayName: "Peer", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }
}
