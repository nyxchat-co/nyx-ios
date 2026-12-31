import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

@Suite(.timeLimit(.minutes(1)))
struct ReactionNotificationTests {
  private static let peerDid = "did:peer:2.EzPeerPairwiseDid"
  private static let ourDid = "did:peer:2.EzOurPairwiseDid"

  @Test(
    "should notify only for another person's reaction to a message of ours in a chat that is shown",
    arguments: [
      (targetIsOurs: true, isMuted: false, isHidden: false, notifies: true),
      (targetIsOurs: false, isMuted: false, isHidden: false, notifies: false),
      (targetIsOurs: true, isMuted: true, isHidden: false, notifies: false),
      (targetIsOurs: true, isMuted: false, isHidden: true, notifies: false),
    ])
  func notifiesForReactionsToOurMessages(
    targetIsOurs: Bool, isMuted: Bool, isHidden: Bool, notifies: Bool
  ) async throws {
    try await expectNotified(
      notifies, targetIsOurs: targetIsOurs, isMuted: isMuted, isHidden: isHidden, isLate: false)
  }

  @Test("should notify nobody of a reaction handed over late")
  func lateReaction() async throws {
    try await expectNotified(
      false, targetIsOurs: true, isMuted: false, isHidden: false, isLate: true)
  }

  private func expectNotified(
    _ notifies: Bool, targetIsOurs: Bool, isMuted: Bool, isHidden: Bool, isLate: Bool
  ) async throws {
    let messages = FakeMessageRepository()
    let notifier = RecordingIncomingNotifier()
    let chat = conversation(isMuted: isMuted, isHidden: isHidden)
    messages.stub { $0.findConversationByParticipantDid = { _ in chat } }
    let handler = IncomingControlFrameHandler(
      sender: ControlFrameSender(
        messageRepository: messages, groupRepository: FakeGroupRepository()),
      repository: FakeMessageControlRepository(), verification: FakeContactVerificationRepository(),
      deletion: FakeMessageDeletionRepository(), messages: messages,
      clock: ManualClock(wallMillis: 1_000_000),
      incomingNotifier: notifier)

    var frame = try JSONObject(
      parsing: reactionFrame(target: targetIsOurs ? Self.ourDid : Self.peerDid))
    if isLate { frame.put(InboundMessageJson.fieldLate, true) }
    try await handler.handleMessage(try #require(frame.serialized()))

    #expect(notifier.kinds == (notifies ? [.reaction] : []))
  }

  private func reactionFrame(target: String) -> String {
    var json = JSONObject()
    json.put("id", "c931c079-0ffd-4efd-888f-e26a25d06957")
    json.put("type", DIDCommType.reaction.rawValue)
    json.put("from", Self.peerDid)
    json.put("to", JSONArray([Self.ourDid]))
    json["body"] = ["id": "m1", "from": .string(target), "emoji": "👍", "at": 5]
    return json.serialized() ?? ""
  }

  private func conversation(isMuted: Bool, isHidden: Bool) -> Conversation {
    Conversation(
      id: "c1", name: nil,
      participants: [
        Participant(
          userId: Self.ourDid, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: Self.peerDid, displayName: "Peer", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, mutedUntil: isMuted ? .max : nil,
      createdAt: 0,
      updatedAt: 0, type: .direct, status: .active, avatarUrl: nil, isHidden: isHidden)
  }
}
