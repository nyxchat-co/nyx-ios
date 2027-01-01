import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A group message that arrives before the roster naming its sender, from the main device that
/// holds it to the row on a linked device that does not know the sender either.
@Suite(.timeLimit(.minutes(1)))
struct SyncHeldGroupFrameTests {
  private static let group = "g1"
  private static let ours = "did:peer:2.EzOurs"
  private static let admin = "did:peer:2.EzAdmin"
  private static let newcomer = "did:peer:2.EzNew"
  private static let now: Int64 = 1_700_000_000_000

  @Test("what the main device kept for a roster reaches the linked device's chat")
  func heldMessageReachesTheLinkedDevice() async throws {
    let main = try await Device(
      own: OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: "l-main",
        linkPeerDid: "l-linked"))
    // Long enough after the main device filed them for both to be late
    let linked = try await Device(
      own: Self.phone, now: Self.now + SyncApplier.lateAfterMs + 1)

    // The newcomer's message is there before the roster: held, and nothing to relay yet
    try await main.arrives("m1", from: Self.newcomer, body: "hello")
    #expect(try await main.message("m1") == nil)
    // The roster releases it, which queues its copy ahead of the roster's own
    try await main.arrives("r1", from: Self.admin, type: .groupMembers, body: Self.newcomer)
    await main.outbox.flush()

    for frame in main.wire.sent {
      try await linked.applier.applySync(messageJson: frame.envelope)
    }

    #expect(linked.inbound.events == ["m1", "r1"], "the copy came ahead of its sender's roster")
    let message = try #require(try await linked.message("m1"))
    #expect(message.conversationId == Self.group)
    #expect(message.content == "hello")
    #expect(linked.notices.events == ["chat"], "the late one is told of once it is filed")
  }

  private static let phone = OwnDeviceRecord(
    id: "main", name: "phone", platform: "ios", main: true, linkOurDid: "l-linked",
    linkPeerDid: "l-main")

  /// A sender who is no member here, and no one a roster is waited for.
  enum NoNewcomer: CaseIterable {
    case leftTheGroup, peerOfADirectChat
  }

  @Test(
    "a message of one who left, or of a direct chat's peer, is not kept for a roster",
    arguments: NoNewcomer.allCases)
  func notHandedOver(_ sender: NoNewcomer) async throws {
    let linked = try await Device(own: Self.phone)
    switch sender {
    case .leftTheGroup:
      var gone = Self.member(Self.newcomer, isSelf: false)
      gone.leftAt = 2
      try await linked.messages.db.groupMembers.insertMember(gone)
    case .peerOfADirectChat:
      try await linked.messages.db.insert(
        conversationRecord(
          id: "c1",
          participants: [
            participant(Self.ours, "Me", isCurrentUser: true),
            participant(Self.newcomer, "Ana", isCurrentUser: false),
          ]))
    }

    let item = SyncItem.recv(
      conv: Self.group, from: Self.newcomer, receivedAt: Self.now,
      inner: SyncInner.inner(
        id: "m1", type: DIDCommType.basicMessage.rawValue, body: "hi", createdTime: Self.now))
    try await linked.applier.applySync(
      messageJson: SyncBody.frameOf([item], from: "l-main", to: "l-linked"))

    #expect(linked.inbound.events.isEmpty)
  }

  /// One device of the account over its own database, with the real stale-list relay, hold buffer,
  /// chat handler, message repository, outbox and applier. A roster is applied as the group
  /// handler applies one: the member is added and what was held for it is released. Its body is
  /// the DID it adds.
  private final class Device: Sendable {
    let messages: MessageHarness
    let wire = ScriptedControlWire()
    let outbox: SyncOutbox
    let applier: SyncApplier
    /// The ids of the documents handed to the handlers.
    let inbound = EffectLog()
    let notices = EffectLog()
    private let relay: StaleListRelay
    private let receive: @Sendable (String) async throws -> Void

    init(own: OwnDeviceRecord, now: Int64 = SyncHeldGroupFrameTests.now) async throws {
      let harness = try MessageHarness()
      messages = harness
      let db = harness.db
      let clock = ManualClock(wallMillis: now)
      let store = SyncStore(database: db.database)
      let outbox = SyncOutbox(
        store: store, devices: db.deviceStore, conversations: db.conversations,
        contacts: db.contacts, wire: wire, draw: { $0.lowerBound }, clock: clock)
      self.outbox = outbox
      let relay = StaleListRelay(
        devices: db.deviceStore, conversations: db.conversations, groupMembers: db.groupMembers,
        outbox: outbox, oweList: { _, _, _ in }, release: { _, _ in true }, clock: clock)
      self.relay = relay

      let members = db.groupMembers
      let groups = FakeGroupRepository()
      groups.stub {
        $0.findGroupIdByMemberDid = { try await members.findMemberByGroupDid($0)?.groupId }
      }
      let held = OSAllocatedUnfairLock<PendingGroupFrames?>(initialState: nil)
      let chat = IncomingChatMessageHandler(
        messageRepository: harness.repository, groupRepository: groups,
        incomingNotifier: RecordingIncomingNotifier(), receipts: RecordingDeliveredReceiptQueue(),
        pendingFrames: Forwarding(target: held))
      let inbound = inbound
      let notices = notices
      let receive: @Sendable (String) async throws -> Void = { document in
        let json = try JSONObject(parsing: document)
        inbound.add(json.optString("id"))
        if json.optString("type") == DIDCommType.groupMembers.rawValue {
          try await members.insertMember(
            SyncHeldGroupFrameTests.member(json.optString("body"), isSelf: false))
          try await held.withLock { $0 }?.release(groupId: SyncHeldGroupFrameTests.group)
        } else {
          try await chat.handleMessage(document)
        }
      }
      self.receive = receive
      let unused: @Sendable () -> IncomingAttachmentMessageHandler = { fatalError("no attachment") }
      let noControl: @Sendable () -> IncomingControlFrameHandler = { fatalError("no control") }
      held.withLock {
        $0 = PendingGroupFrames(
          database: db.database, messageRepository: harness.repository, chatHandler: { chat },
          attachmentHandler: unused, controlHandler: noControl,
          relayStale: { try await relay.check(messageJson: $0, newCall: false) }, clock: clock)
      }

      let transaction = GRDBTransactionRunner(database: db.database)
      applier = SyncApplier(
        store: store, devices: db.deviceStore, conversations: db.conversations,
        messages: db.messages, contacts: db.contacts, groupMembers: db.groupMembers,
        transaction: transaction,
        control: MessageControlRepositoryImpl(
          messageStore: db.messages, conversationStore: db.conversations,
          groupPendingFrameStore: GroupPendingFrameStore(database: db.database),
          contactStore: db.contacts, groupMemberStore: db.groupMembers, transaction: transaction,
          clock: clock),
        deletion: FakeMessageDeletionRepository(),
        effects: SyncEffects(
          readvertise: { _ in }, inbound: receive, applySettings: { _, _ in }, tellLevel: {},
          mainLevelMoved: {},
          members: { _ in }, readElsewhere: {}, quietNotice: { notices.add("\($0)") }),
        relay: relay, clock: clock)

      try await db.deviceStore.putOwnDevice(own)
      try await db.insert(
        conversationRecord(id: SyncHeldGroupFrameTests.group, type: .group, participants: []))
      try await members.insertMember(
        SyncHeldGroupFrameTests.member(SyncHeldGroupFrameTests.ours, isSelf: true))
      try await members.insertMember(
        SyncHeldGroupFrameTests.member(SyncHeldGroupFrameTests.admin, isSelf: false))
    }

    /// A frame of the socket: the handlers, then the stale-list check, as the pipeline runs them.
    func arrives(
      _ id: String, from: String, type: DIDCommType = .basicMessage, body: String
    ) async throws {
      let document = InboundMessageJson.render(
        InboundMessageJson.build(
          id: id, type: type.rawValue, from: from, to: [SyncHeldGroupFrameTests.ours], body: body,
          receivedAt: SyncHeldGroupFrameTests.now, channel: InboundChannel.ratchet))
      try await receive(document)
      try await relay.check(messageJson: document, newCall: false)
    }

    func message(_ wireId: String) async throws -> MessageRecord? {
      try await messages.db.messages.findBySenderAndWireId(
        senderDid: SyncHeldGroupFrameTests.newcomer, wireId: wireId)
    }
  }

  private static func member(_ did: String, isSelf: Bool) -> GroupMemberRecord {
    GroupMemberRecord(groupId: group, groupDid: did, displayName: "", isSelf: isSelf, addedAt: 1)
  }

  private struct Forwarding: PendingGroupFrameBuffer {
    let target: OSAllocatedUnfairLock<PendingGroupFrames?>

    func hold(frame: String, from: String, wireId: String) async throws {
      try await target.withLock { $0 }?.hold(frame: frame, from: from, wireId: wireId)
    }

    func release(groupId: String) async throws {
      try await target.withLock { $0 }?.release(groupId: groupId)
    }
  }
}
