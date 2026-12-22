import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `IncomingChatDeleteHandler`: nyx-android's `IncomingChatDeleteHandlerTest`. The frame is the
/// fixture's, from the peer of a direct chat; a sender that resolves to anything else changes
/// nothing.
@Suite(.timeLimit(.minutes(1)))
struct IncomingChatDeleteHandlerTests {
  private static let peerDid = "did:key:zAliceChatDid"
  private static let ourDid = "did:key:zBobChatDid"

  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let deletion = FakeMessageDeletionRepository()
  private let handler: IncomingChatDeleteHandler

  init() {
    handler = IncomingChatDeleteHandler(
      sender: ControlFrameSender(messageRepository: messages, groupRepository: groups),
      messages: messages, deletion: deletion, log: RecordingLogSink().log(.chat))
  }

  private func frame(from: String = peerDid, type: String = DIDCommType.chatDelete.rawValue)
    -> String
  {
    var json = JSONObject()
    json.put("id", "0b0e2a52-6a3c-4f64-9d0e-5a1b7d3c9e01")
    json.put("type", type)
    json.put("from", from)
    json.put("to", JSONArray([Self.ourDid]))
    json.put("body", JSONObject())
    return json.serialized() ?? ""
  }

  private func conversation(_ type: ConversationType) -> Conversation {
    Conversation(
      id: "c1", name: nil,
      participants: [
        Participant(
          userId: Self.ourDid, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: Self.peerDid, displayName: "Alice", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }

  private func given(_ found: Conversation?) {
    messages.stub { stubs in stubs.findConversationByParticipantDid = { _ in found } }
  }

  @Test("should delete the direct chat of the sender, with its blobs and notification")
  func deletesTheDirectChat() async throws {
    given(conversation(.direct))
    let leftovers = ConversationLeftovers(blobIds: ["blob-1"], hadUnread: true)
    deletion.stub { stubs in stubs.leftoversOf = { _ in leftovers } }

    try await handler.handleMessage(frame())

    #expect(messages.calls.contains(.deleteConversation("c1")))
    // The blobs and the notification follow on a task of their own
    await waitUntil { deletion.calls.count == 2 }
    #expect(
      deletion.calls == [
        .leftoversOf(conversationId: "c1"),
        .clearLeftovers(conversationId: "c1", leftovers: leftovers, withdrawNotifications: true),
      ])
  }

  @Test("should close the chat of a blocked sender and keep its history")
  func closesABlockedChat() async throws {
    var blocked = conversation(.direct)
    blocked.blocked = true
    given(blocked)

    try await handler.handleMessage(frame())

    #expect(
      messages.calls.contains(.updateConversationStatus(conversationId: "c1", status: .closed)))
    #expect(!messages.calls.contains(.deleteConversation("c1")))
  }

  @Test("should change nothing for a sender that is no direct chat's, or a frame of another type")
  func changesNothing() async throws {
    // a whistle thread, a DID no chat knows, and our own DID
    for found in [conversation(.whistle), nil, conversation(.noteToSelf)] {
      given(found)
      try await handler.handleMessage(frame())
    }
    given(conversation(.direct))
    try await handler.handleMessage(frame(from: Self.ourDid))
    try await handler.handleMessage(frame(type: "https://didcomm.org/navia/1.0/message-delete"))
    try await handler.handleMessage("not json")

    #expect(!messages.calls.contains(.deleteConversation("c1")))
    #expect(deletion.calls.isEmpty)
  }

  @Test("should change nothing for a member of a group, whose chat it can never close")
  func groupMemberChangesNothing() async throws {
    // No direct chat knows the DID; the member table names it as a member of a group
    given(nil)
    let group = conversation(.group)
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in group.id }
      stubs.getOurGroupDid = { _ in Self.ourDid }
    }
    messages.stub { stubs in stubs.getConversationById = { _ in group } }

    try await handler.handleMessage(frame())

    #expect(!messages.calls.contains(.deleteConversation("c1")))
    #expect(deletion.calls.isEmpty)
  }

  @Test("should do nothing for a replay, which finds no chat")
  func replay() async throws {
    given(conversation(.direct))
    try await handler.handleMessage(frame())
    given(nil)
    try await handler.handleMessage(frame())

    #expect(messages.calls.filter { $0 == .deleteConversation("c1") }.count == 1)
  }

  @Test("should rethrow a failed delete, so the journal runs the frame again")
  func failedDeleteIsRetried() async throws {
    given(conversation(.direct))
    messages.stub { stubs in stubs.deleteConversation = { _ in throw TestFailure("locked") } }

    await #expect(throws: TestFailure.self) { try await handler.handleMessage(frame()) }
    #expect(deletion.calls.count == 1)
  }
}
