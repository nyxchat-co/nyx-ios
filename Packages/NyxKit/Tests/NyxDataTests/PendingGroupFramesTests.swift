import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The buffer for a group member's frames that arrive before the roster naming them: nyx-android's
/// `PendingGroupFramesTest`, as a table of what is held, what the clock does and which frames the
/// handlers see once the senders are members.
@Suite(.timeLimit(.minutes(1)))
struct PendingGroupFramesTests {
  private static let groupId = "group-1"
  private static let ourDid = "did:key:zOurGroupDid"
  private static let bobDid = "did:key:zBobGroupDid"
  private static let eveDid = "did:key:zEveGroupDid"
  private static let chat = DIDCommType.basicMessage.rawValue
  private static let attachment = DIDCommType.attachment.rawValue
  private static let now: Int64 = 10_000_000_000
  private static let largeBody = 180_000

  struct Frame {
    let id: String
    let from: String
    var type = PendingGroupFramesTests.chat
    var to = PendingGroupFramesTests.ourDid
    var bodyLength = 5
    var bodyBytes: Int64 = 100
  }

  struct Scenario: CustomTestStringConvertible, Sendable {
    let name: String
    let frames: [Frame]
    var wait: Int64 = 0
    let members: [String]
    /// The wire ids the handlers look up, in order, over two releases.
    let handled: [String]
    var testDescription: String { name }
  }

  static let scenarios: [Scenario] = [
    Scenario(
      name: "held frames are replayed oldest first, once, when their sender is a member",
      frames: [
        Frame(id: "id-1", from: bobDid), Frame(id: "id-2", from: bobDid, type: attachment),
      ],
      members: [bobDid], handled: ["id-1", "id-2"]),
    Scenario(
      name: "frames of a sender the roster still does not name stay held",
      frames: [Frame(id: "id-1", from: bobDid)], members: [], handled: []),
    Scenario(
      name: "a frame not addressed to a group of ours is not held",
      frames: [Frame(id: "id-1", from: bobDid, to: "did:peer:2.Ez")], members: [bobDid],
      handled: []),
    Scenario(
      name: "a redelivered frame is held once",
      frames: [Frame(id: "id-1", from: bobDid), Frame(id: "id-1", from: bobDid)],
      members: [bobDid], handled: ["id-1"]),
    Scenario(
      name: "a frame older than the age limit is dropped",
      frames: [Frame(id: "id-1", from: bobDid)],
      wait: AppConstants.Group.pendingFrameMaxAgeMs + 1, members: [bobDid], handled: []),
    Scenario(
      name: "one sender keeps its newest frames and cannot push out another sender's",
      frames: [Frame(id: "bob-1", from: bobDid)]
        + (0..<AppConstants.Group.maxPendingFramesPerSender + 10).map {
          Frame(id: "eve-\($0)", from: eveDid)
        },
      members: [bobDid, eveDid],
      handled: ["bob-1"]
        + (10..<AppConstants.Group.maxPendingFramesPerSender + 10).map { "eve-\($0)" }),
    Scenario(
      name: "the group keeps at most its bound of frames, newest first to stay",
      frames: (0..<6).flatMap { sender in
        (0..<AppConstants.Group.maxPendingFramesPerSender).map {
          Frame(id: "s\(sender)-\($0)", from: "did:key:zSender\(sender)")
        }
      },
      members: (0..<6).map { "did:key:zSender\($0)" },
      handled: (0..<6).flatMap { sender in
        (0..<AppConstants.Group.maxPendingFramesPerSender).map { "s\(sender)-\($0)" }
      }.suffix(AppConstants.Group.maxPendingFramesPerGroup).map { $0 }),
    Scenario(
      name: "a chat text over the byte cap is refused, one at it is held",
      frames: [
        Frame(id: "big", from: bobDid, bodyLength: MessageText.maxChatTextBytes + 1),
        Frame(id: "fits", from: bobDid, bodyLength: MessageText.maxChatTextBytes),
      ],
      members: [bobDid], handled: ["fits"]),
    Scenario(
      name: "a descriptor over the receiver's body cap is refused, one at it is held",
      frames: [
        Frame(
          id: "big", from: bobDid, type: attachment,
          bodyBytes: Int64(AttachmentDescriptorCodec.receiverMaxBodyBytes + 1)),
        Frame(
          id: "fits", from: bobDid, type: attachment,
          bodyBytes: Int64(AttachmentDescriptorCodec.receiverMaxBodyBytes)),
      ],
      members: [bobDid], handled: ["fits"]),
    Scenario(
      name: "one sender's bytes are trimmed to its newest frames before the group's",
      frames: [Frame(id: "bob-1", from: bobDid, bodyLength: largeBody)]
        + (0..<8).map { Frame(id: "eve-\($0)", from: eveDid, bodyLength: largeBody) },
      members: [bobDid, eveDid],
      handled: ["bob-1"] + (3..<8).map { "eve-\($0)" }),
    Scenario(
      name: "the group's bytes are capped, the oldest frames going first",
      frames: (0..<6).flatMap { sender in
        (0..<4).map {
          Frame(id: "s\(sender)-\($0)", from: "did:key:zSender\(sender)", bodyLength: largeBody)
        }
      },
      members: (0..<6).map { "did:key:zSender\($0)" },
      handled: (0..<6).flatMap { sender in (0..<4).map { "s\(sender)-\($0)" } }.dropFirst().map {
        $0
      }),
  ]

  /// The buffer over a real database, with the real chat and attachment handlers over fakes: a
  /// handler that finds no conversation for a sender holds the frame again, through `forwarding`.
  private final class Rig: Sendable {
    let db: TestDatabase
    let messages = FakeMessageRepository()
    let groups = FakeGroupRepository()
    let clock = ManualClock(wallMillis: PendingGroupFramesTests.now)
    let forwarding = ForwardingBuffer()
    let pending: PendingGroupFrames
    /// The wire ids the stale-list check was asked about, and whether it fails.
    let checked = OSAllocatedUnfairLock(initialState: [String]())
    let checkFails = OSAllocatedUnfairLock(initialState: false)

    init(memberLookup: (@Sendable (String) async throws -> String?)? = nil) async throws {
      let db = try TestDatabase()
      self.db = db
      let members = db.groupMembers
      try await db.conversations.insertConversation(
        ConversationMapper.toEntity(PendingGroupFramesTests.groupConversation))
      try await members.insertMember(
        GroupMemberRecord(
          groupId: PendingGroupFramesTests.groupId, groupDid: PendingGroupFramesTests.ourDid,
          displayName: "", isSelf: true, addedAt: 1))
      messages.stub { stubs in
        stubs.getConversationById = {
          $0 == PendingGroupFramesTests.groupId ? PendingGroupFramesTests.groupConversation : nil
        }
      }
      groups.stub { stubs in
        stubs.findGroupIdByMemberDid =
          memberLookup ?? { try await members.findMemberByGroupDid($0)?.groupId }
      }
      let chat = IncomingChatMessageHandler(
        messageRepository: messages, groupRepository: groups,
        incomingNotifier: RecordingIncomingNotifier(), receipts: RecordingDeliveredReceiptQueue(),
        pendingFrames: forwarding)
      let attachment = IncomingAttachmentMessageHandler(
        messageRepository: messages, groupRepository: groups,
        incomingAttachments: FakeIncomingAttachmentRepository(),
        transfers: FakeAttachmentTransferRepository(),
        incomingNotifier: RecordingIncomingNotifier(), receipts: RecordingDeliveredReceiptQueue(),
        pendingFrames: forwarding)
      let control = IncomingControlFrameHandler(
        sender: ControlFrameSender(messageRepository: messages, groupRepository: groups),
        repository: FakeMessageControlRepository(),
        verification: FakeContactVerificationRepository(),
        deletion: FakeMessageDeletionRepository(),
        messages: messages, clock: clock, pendingFrames: forwarding)
      pending = PendingGroupFrames(
        database: db.database, messageRepository: messages, chatHandler: { chat },
        attachmentHandler: { attachment },
        controlHandler: { control },
        relayStale: { [checked, checkFails] frame in
          if checkFails.withLock({ $0 }) { throw TestFailure("the queue could not be written") }
          let id = try JSONObject(parsing: frame).optString("id")
          checked.withLock { $0.append(id) }
        }, clock: clock)
      forwarding.target = pending
    }

    func join(_ dids: [String]) async throws {
      for did in dids {
        try await db.groupMembers.insertMember(
          GroupMemberRecord(
            groupId: PendingGroupFramesTests.groupId, groupDid: did, displayName: "",
            isSelf: false, addedAt: 2))
      }
    }

    func hold(_ frames: [Frame]) async throws {
      for frame in frames {
        try await pending.hold(
          frame: PendingGroupFramesTests.json(frame), from: frame.from, wireId: frame.id)
      }
    }

    var lookedUp: [String] { PendingGroupFramesTests.lookedUp(messages) }

    var rows: Int {
      get async throws {
        try await db.database.read { db in
          try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM group_pending_frames") ?? 0
        }
      }
    }
  }

  /// The buffer the handlers hold frames through, which is the one under test once it exists.
  private final class ForwardingBuffer: PendingGroupFrameBuffer {
    private let state = OSAllocatedUnfairLock<(any PendingGroupFrameBuffer)?>(initialState: nil)

    var target: (any PendingGroupFrameBuffer)? {
      get { state.withLock { $0 } }
      set { state.withLock { $0 = newValue } }
    }

    func hold(frame: String, from: String, wireId: String) async throws {
      try await target?.hold(frame: frame, from: from, wireId: wireId)
    }

    func release(groupId: String) async throws {
      try await target?.release(groupId: groupId)
    }
  }

  @Test("holds and replays group frames by sender, age, size and bound", arguments: scenarios)
  func holdsAndReplays(_ scenario: Scenario) async throws {
    let rig = try await Rig()

    try await rig.hold(scenario.frames)
    try await rig.pending.release(groupId: Self.groupId)
    #expect(rig.lookedUp.isEmpty)

    try await rig.join(scenario.members)
    rig.clock.advance(by: .milliseconds(scenario.wait))
    try await rig.pending.release(groupId: Self.groupId)
    try await rig.pending.release(groupId: Self.groupId)

    #expect(rig.lookedUp == scenario.handled)
  }

  @Test("a handler that fails on release keeps its row, release throws, and the next one retries")
  func failedHandlerKeepsRow() async throws {
    let rig = try await Rig()
    let failing = OSAllocatedUnfairLock(initialState: true)
    rig.messages.stub { stubs in
      stubs.saveIncomingMessage = { _ in
        if failing.withLock({ $0 }) { throw TestFailure("database locked") }
        return IncomingSave(stored: true)
      }
    }
    try await rig.hold([Frame(id: "id-1", from: Self.bobDid), Frame(id: "id-2", from: Self.bobDid)])
    try await rig.join([Self.bobDid])

    await #expect(throws: TestFailure.self) {
      try await rig.pending.release(groupId: Self.groupId)
    }

    // Every frame had its turn, and both stay
    #expect(rig.lookedUp == ["id-1", "id-2"])
    #expect(try await rig.rows == 2)

    failing.withLock { $0 = false }
    try await rig.pending.release(groupId: Self.groupId)

    #expect(try await rig.rows == 0)
  }

  @Test("a released frame goes through the stale-list check, and stays until that has passed")
  func releasedFrameIsChecked() async throws {
    let rig = try await Rig()
    try await rig.hold([Frame(id: "id-1", from: Self.bobDid)])
    try await rig.join([Self.bobDid])
    rig.checkFails.withLock { $0 = true }

    await #expect(throws: TestFailure.self) {
      try await rig.pending.release(groupId: Self.groupId)
    }
    #expect(try await rig.rows == 1)

    rig.checkFails.withLock { $0 = false }
    try await rig.pending.release(groupId: Self.groupId)

    #expect(rig.checked.withLock { $0 } == ["id-1"])
    #expect(try await rig.rows == 0)
  }

  @Test("a frame the handler holds again, its sender still unknown, keeps its row")
  func heldAgainKeepsRow() async throws {
    // The member table names Bob, but the handler's own lookup does not yet
    let rig = try await Rig(memberLookup: { _ in nil })
    try await rig.hold([Frame(id: "id-1", from: Self.bobDid)])
    try await rig.join([Self.bobDid])

    try await rig.pending.release(groupId: Self.groupId)

    #expect(rig.lookedUp == ["id-1"])
    #expect(rig.checked.withLock { $0 }.isEmpty)
    #expect(try await rig.rows == 1)
  }

  @Test("the regular prune drops frames past their age and keeps younger ones")
  func pruneDropsExpiredFrames() async throws {
    let rig = try await Rig()
    try await rig.hold([Frame(id: "old", from: Self.bobDid)])
    rig.clock.advance(by: .milliseconds(AppConstants.Group.pendingFrameMaxAgeMs / 2))
    try await rig.hold([Frame(id: "young", from: Self.bobDid)])
    rig.clock.advance(by: .milliseconds(AppConstants.Group.pendingFrameMaxAgeMs / 2 + 1))
    let control = MessageControlRepositoryImpl(
      messageStore: MessageStore(database: rig.db.database),
      conversationStore: rig.db.conversations,
      groupPendingFrameStore: GroupPendingFrameStore(database: rig.db.database),
      contactStore: rig.db.contacts, groupMemberStore: rig.db.groupMembers,
      transaction: GRDBTransactionRunner(database: rig.db.database), clock: rig.clock)

    let pruned = try await control.pruneExpired()

    #expect(pruned == 1)
    #expect(try await rig.rows == 1)
  }

  static var groupConversation: Conversation {
    Conversation(
      id: groupId, name: "Projekat", participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 1, updatedAt: 1, type: .group,
      status: .active, avatarUrl: nil)
  }

  static func json(_ frame: Frame) -> String {
    var object = jsonObject(["id": frame.id, "type": frame.type, "from": frame.from])
    object.put("to", JSONArray([frame.to]))
    object.put("body", String(repeating: "x", count: frame.bodyLength))
    object.put(InboundBodySize.fieldBodyBytes, frame.bodyBytes)
    return object.serialized() ?? ""
  }

  /// The wire ids the handlers looked up to see whether a frame was already stored. The look-up a
  /// handler makes right after it saved a message, to see whether a delete erased it meanwhile, is
  /// not one of them.
  static func lookedUp(_ messages: FakeMessageRepository) -> [String] {
    var savedWireId: String?
    var ids: [String] = []
    for call in messages.calls {
      if case .findMessage(_, let wireId) = call, wireId != savedWireId { ids.append(wireId) }
      if case .saveIncomingMessage(let message) = call {
        savedWireId = message.wireId
      } else {
        savedWireId = nil
      }
    }
    return ids
  }
}
