import Foundation
import NyxCallProtocol
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// The group call frames in `IncomingControlFrameHandler`: a start or an end counts only from a
/// member of the group it names, and only in a group chat.
@Suite(.timeLimit(.minutes(1)))
struct IncomingGroupCallFrameTests {
  private static let memberDid = "did:peer:2.EzMemberGroupDid"
  private static let ourGroupDid = "did:peer:2.EzOurGroupDid"
  private static let callId = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"

  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let inbox = RecordingGroupCallInbox()
  private let ringKeys = RecordingRingKeyInbox()
  private let notifier = RecordingIncomingNotifier()
  private let logSink = RecordingLogSink()
  private let handler: IncomingControlFrameHandler

  init() {
    let sender = ControlFrameSender(messageRepository: messages, groupRepository: groups)
    handler = IncomingControlFrameHandler(
      sender: sender, repository: FakeMessageControlRepository(),
      verification: FakeContactVerificationRepository(), deletion: FakeMessageDeletionRepository(),
      chatDelete: IncomingChatDeleteHandler(
        sender: sender, messages: messages, deletion: FakeMessageDeletionRepository(),
        log: logSink.log(.chat)),
      clock: ManualClock(wallMillis: 1_000_000), incomingNotifier: notifier, groupCalls: inbox,
      ringKeys: ringKeys, log: logSink.log(.chat))
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { $0 == Self.memberDid ? "g1" : nil }
      stubs.getOurGroupDid = { _ in Self.ourGroupDid }
    }
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { _ in nil }
      stubs.getConversationById = { id in id == "g1" ? Self.group() : nil }
    }
  }

  private static func group() -> Conversation {
    Conversation(
      id: "g1", name: "Family",
      participants: [
        Participant(
          userId: Self.ourGroupDid, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: Self.memberDid, displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ], lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
      type: .group, status: .active, avatarUrl: nil)
  }

  private func frame(_ type: DIDCommType, from: String, body: JSONObject) -> String {
    ControlEnvelope.frame(type, body: body, from: from, to: Self.ourGroupDid)
  }

  private func start(groupId: String) -> JSONObject {
    GroupCallStartBody(
      groupId: groupId, callId: Self.callId, secret: .random(), video: false
    ).encoded()
  }

  @Test("a member's start for the group it is in reaches the inbox")
  func memberStart() async throws {
    try await handler.handleMessage(
      frame(.gcallStart, from: Self.memberDid, body: start(groupId: "g1")))

    #expect(inbox.starts == [Self.callId])
    #expect(inbox.startSenders == [Self.memberDid])
    // Whoever rings the call posts its notice, or none
    #expect(notifier.kinds.isEmpty)
  }

  @Test("a start from a stranger, or for another group, is dropped")
  func strangerAndOtherGroup() async throws {
    try await handler.handleMessage(
      frame(.gcallStart, from: "did:peer:2.EzStranger", body: start(groupId: "g1")))
    try await handler.handleMessage(
      frame(.gcallStart, from: Self.memberDid, body: start(groupId: "g2")))

    #expect(inbox.starts.isEmpty)
  }

  @Test(
    "the plain ring key is a main device's, the device type a linked one's, filed under it",
    arguments: [
      (DIDCommType.gcallRingKey, nil, "did:peer:2.EzMemberGroupDid"),
      (.gcallRingKey, "did:peer:2.EzTablet", nil),
      (.gcallRingKeyDevice, "did:peer:2.EzTablet", "did:peer:2.EzTablet"),
      (.gcallRingKeyDevice, nil, nil),
    ] as [(DIDCommType, String?, String?)])
  func ringKeyByItsSender(type: DIDCommType, via: String?, filed: String?) async throws {
    let body = GroupRingKeyBody(groupId: "g1", key: Data(repeating: 1, count: 32), n: 5)
    let message = try JSONObject(
      parsing: frame(type, from: Self.memberDid, body: body.encoded()))
    var received = message
    if let via { received.put(InboundMessageJson.fieldVia, via) }

    try await handler.handleMessage(#require(received.serialized()))

    #expect(ringKeys.filed == (filed.map { [$0] } ?? []))
  }

  @Test("an end for the group of its sender reaches the inbox, and one for another does not")
  func endIsPerGroup() async throws {
    let body = { (group: String) in
      GroupCallEndBody(groupId: group, callId: Self.callId).encoded()
    }

    try await handler.handleMessage(frame(.gcallEnd, from: Self.memberDid, body: body("g2")))
    try await handler.handleMessage(frame(.gcallEnd, from: Self.memberDid, body: body("g1")))

    #expect(inbox.ends == [Self.callId])
  }
}

private final class RecordingRingKeyInbox: GroupRingKeyInbox, @unchecked Sendable {
  private let lock = NSLock()
  private var senders: [String] = []

  var filed: [String] { lock.withLock { senders } }

  func applyRingKey(_ body: GroupRingKeyBody, from: String) async throws -> Bool {
    lock.withLock { senders.append(from) }
    return true
  }
}

private final class RecordingGroupCallInbox: GroupCallInbox, @unchecked Sendable {
  private let lock = NSLock()
  private var started: [(String, String)] = []
  private var ended: [String] = []

  var starts: [String] { lock.withLock { started.map(\.0) } }
  var startSenders: [String] { lock.withLock { started.map(\.1) } }
  var ends: [String] { lock.withLock { ended } }

  func applyStart(
    _ start: GroupCallStartBody, from: String, conversation: Conversation, receivedAt: Int64
  ) async throws -> Bool {
    lock.withLock { started.append((start.callId, from)) }
    return true
  }

  func applyEnd(_ end: GroupCallEndBody, from: String, at: Int64) async throws -> Bool {
    lock.withLock { ended.append(end.callId) }
    return true
  }
}
