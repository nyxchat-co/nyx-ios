import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `ReceiveDidAttributesReader`: what one advertise of one of our DIDs says, worked out from the
/// database at the moment the writer asks (`docs/protocols/push.md`, "Advertise attributes and
/// hints" table). Ported from nyx-android's `ReceiveDidAttributesReaderTest`.
///
/// Android mocks the two DAOs; here the rows sit in a real SQLCipher database, read by the
/// real stores, and `stored(_:)` replaces the conversation rows a test holds.
@Suite(.timeLimit(.minutes(1)))
struct ReceiveDidAttributesReaderTests {
  static let ourDID = "did:peer:2.Ez6LSourDid"
  static let peerDID = "did:peer:2.Ez6LSpeerDid"
  static let groupID = "group-1"
  static let now: Int64 = 10_000_000_000
  static let ttl = AppConstants.Invite.pendingRequestTTL.wholeMilliseconds

  let storage: TestDatabase
  let reader: ReceiveDidAttributesReader

  init() throws {
    storage = try TestDatabase()
    reader = ReceiveDidAttributesReader(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      now: { Self.now })
  }

  // MARK: A DID coming into use

  @Test("an opening DID carries its class and accepts a message wake, whatever Room holds")
  func openingDid() async throws {
    try await stored(row(.direct, .closed, muted: true))
    for didClass in DidClass.allCases {
      #expect(
        try await reader.attributesFor(Self.ourDID, request: .opening(didClass))
          == AdvertiseAttrs.of(didClass))
    }
  }

  // MARK: A whistle DID

  @Test("a whistle row is nothing this reader advertises: a change to it is the closing advertise")
  func whistleRowIsNotAdvertised() async throws {
    // A whistle DID is never advertised, so no pass lists it and the writer is never asked for one
    try await stored(row(.whistle, .active))

    #expect(try await changed() == AdvertiseAttrs.closing)
  }

  @Test("a chat muted for a time is advertised as a chat: nothing advertises again when it ends")
  func timedMuteKeepsTheWake() async throws {
    var timed = row(.direct, .active)
    timed.mutedUntil = Self.now + 3_600_000
    try await stored(timed)

    #expect(try await listed(.conversation) == AdvertiseAttrs.of(.chat, muted: false))
  }

  @Test("a hidden chat DID is class chat, as a chat that is not hidden")
  func hiddenChatDid() async throws {
    try await stored(row(.direct, .active, hidden: true))

    #expect(try await changed() == AdvertiseAttrs.of(.chat))
  }

  // MARK: The pass: invite source

  @Test("an invite DID is class connection and wakes for a message")
  func inviteDid() async throws {
    #expect(try await listed(.invite) == AdvertiseAttrs.of(.connection))
  }

  @Test("an invite DID whose accept is still finishing on a PENDING row stays class connection")
  func inviteDidOnAPendingRow() async throws {
    try await stored(row(.direct, .pending, createdAt: Self.now))

    #expect(try await listed(.invite) == AdvertiseAttrs.of(.connection))
  }

  @Test("an invite DID whose conversation went ACTIVE is advertised as that conversation")
  func inviteDidOnAnActiveRow() async throws {
    try await stored(row(.direct, .active, muted: true))

    #expect(try await listed(.invite) == AdvertiseAttrs.of(.chat, muted: true))
  }

  // MARK: The pass: conversation source

  @Test("our DID on an ACTIVE DIRECT conversation is class chat, without a wake while muted")
  func activeDirectConversation() async throws {
    try await stored(row(.direct, .active))
    #expect(try await listed(.conversation) == AdvertiseAttrs.of(.chat))

    try await stored(row(.direct, .active, muted: true))
    #expect(try await listed(.conversation) == AdvertiseAttrs.of(.chat, muted: true))
  }

  @Test("our DID on a PENDING DIRECT conversation is class connection until the invite TTL ends")
  func pendingDirectConversation() async throws {
    try await stored(row(.direct, .pending, createdAt: Self.now - Self.ttl))
    #expect(try await listed(.conversation) == AdvertiseAttrs.of(.connection))

    try await stored(row(.direct, .pending, createdAt: Self.now - Self.ttl - 1))
    #expect(try await listed(.conversation) == nil)
  }

  @Test("our group DID is class chat, without a wake while the group is muted")
  func ourGroupDid() async throws {
    try await ourGroup(muted: false)
    #expect(try await listed(.conversation) == AdvertiseAttrs.of(.chat))

    try await ourGroup(muted: true)
    #expect(try await listed(.conversation) == AdvertiseAttrs.of(.chat, muted: true))
  }

  struct RingRow: Sendable, CustomTestStringConvertible {
    let name: String
    let members: Int
    let mutedUntil: Int64?
    let hidden: Bool
    let wake: Set<WakeType>

    var testDescription: String { name }
  }

  static let ringRows: [RingRow] = [
    RingRow(
      name: "unmuted and visible", members: 3, mutedUntil: nil, hidden: false,
      wake: [.message, .ring]),
    RingRow(
      name: "eight members", members: 8, mutedUntil: nil, hidden: false, wake: [.message, .ring]),
    RingRow(name: "nine members", members: 9, mutedUntil: nil, hidden: false, wake: [.message]),
    RingRow(
      name: "a timed mute", members: 3, mutedUntil: now + 3_600_000, hidden: false,
      wake: [.message]),
    RingRow(
      name: "a timed mute that ended", members: 3, mutedUntil: now, hidden: false,
      wake: [.message, .ring]),
    RingRow(name: "hidden", members: 3, mutedUntil: nil, hidden: true, wake: [.message]),
    RingRow(name: "muted for always", members: 3, mutedUntil: .max, hidden: false, wake: []),
  ]

  @Test(
    "with calls on, our group DID is callable by its ring key, and rings only small, unmuted and visible",
    arguments: ringRows)
  func ourGroupDidIsRung(_ ring: RingRow) async throws {
    let keys = GroupRingKeyStore(database: storage.database)
    let reader = ReceiveDidAttributesReader(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      callStore: storage.calls, ringKeys: keys, now: { Self.now })
    var group = row(.group, .active, hidden: ring.hidden, id: Self.groupID)
    group.mutedUntil = ring.mutedUntil
    try await storage.conversations.insertConversation(group)
    for index in 0..<ring.members {
      try await storage.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: Self.groupID,
          groupDid: index == 0 ? Self.ourDID : "did:peer:2.Ez6LSmember\(index)",
          displayName: "M", isSelf: index == 0, addedAt: 0))
    }
    let key = Data(repeating: 7, count: 32)
    try await keys.renew(groupId: Self.groupID, did: Self.ourDID, key: key, n: 1)

    let attrs = try #require(
      try await reader.attributesFor(Self.ourDID, request: .listed(.conversation)))
    #expect(attrs.wake == ring.wake)
    #expect(attrs.groupVerifier == GroupCallRing.verifier(key: key, did: Self.ourDID))
  }

  @Test("our group DID without a ring key of its own is not callable")
  func ourGroupDidWithoutAKey() async throws {
    let reader = ReceiveDidAttributesReader(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      callStore: storage.calls, ringKeys: GroupRingKeyStore(database: storage.database),
      now: { Self.now })
    try await ourGroup(muted: false)
    #expect(
      try await reader.attributesFor(Self.ourDID, request: .listed(.conversation))
        == AdvertiseAttrs.of(.chat))
  }

  @Test(
    "with calls on, a direct chat rings only while it is neither muted nor hidden",
    arguments: [
      (nil, false, Set<WakeType>([.message, .ring])),
      (now + 3_600_000, false, [.message]),
      (now, false, [.message, .ring]),
      (nil, true, [.message]),
    ] as [(Int64?, Bool, Set<WakeType>)])
  func directChatRings(mutedUntil: Int64?, hidden: Bool, wake: Set<WakeType>) async throws {
    let reader = ReceiveDidAttributesReader(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      callStore: storage.calls, now: { Self.now })
    var chat = row(.direct, .active, hidden: hidden)
    chat.mutedUntil = mutedUntil
    try await stored(chat)
    let attrs = try #require(try await changed(reader))
    #expect(attrs.wake == wake)
    #expect(attrs.callPeer == Self.peerDID)
  }

  @Test(
    "a DID of a linked device that no call is taken from is no number to ring, and still a chat's",
    arguments: [true, false])
  func linkedDid(mayCall: Bool) async throws {
    let device = "did:peer:2.Ez6LSdeviceDid"
    let reader = ReceiveDidAttributesReader(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      callStore: storage.calls, deviceStore: storage.deviceStore, mayCall: { _ in mayCall },
      now: { Self.now })
    try await stored(row(.direct, .active))
    try await storage.deviceStore.putThisDevice(
      DeviceRecord(rootDid: Self.ourDID, deviceDid: device, ik: Data([1]), thisDevice: true))

    let attrs = try #require(try await reader.attributesFor(device, request: .changed))

    #expect(attrs.didClass == .chat)
    #expect(attrs.callPeer == (mayCall ? Self.peerDID : nil))
  }

  @Test("a conversation deleted since the pass listed it is skipped")
  func deletedConversationIsSkipped() async throws {
    #expect(try await listed(.conversation) == nil)
  }

  @Test("a peer's DID on a row is not ours, so it is not advertised as that row")
  func peerDidIsNotOurs() async throws {
    // Given a row where the DID asked about is the peer's, as the substring query can return
    try await stored(row(.direct, .active, ours: Self.peerDID, peer: Self.ourDID))

    #expect(try await listed(.conversation) == nil)
  }

  // MARK: A chat moving back to the main account

  @Test(
    "the new DID of a move back reads the chat as it stands, so mute holds from its first advertise and a change is not a closing one"
  )
  func newDidOfAMoveBack() async throws {
    let mailboxes = MailboxStore(database: storage.database)
    let newDid = "did:peer:2.Ez6LSmainNew"
    let reader = ReceiveDidAttributesReader(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      mailboxStore: mailboxes, now: { Self.now })
    try await stored(row(.direct, .active, muted: true))
    try await mailboxes.insert(
      MailboxRecord(did: Self.ourDID, wakeKey: Data(repeating: 1, count: 32), state: .active))
    #expect(try await reader.attributesFor(newDid, request: .changed) == AdvertiseAttrs.closing)

    try await mailboxes.bindMoveBack(did: Self.ourDID, newDid: newDid)

    let muted = AdvertiseAttrs.of(.chat, muted: true)
    #expect(try await reader.attributesFor(newDid, request: .listed(.conversation)) == muted)
    #expect(try await reader.attributesFor(newDid, request: .changed) == muted)
  }

  // MARK: A change

  @Test("a change reads the conversation as it is now")
  func changeReadsTheConversationNow() async throws {
    try await stored(row(.direct, .active, muted: true))
    #expect(try await changed() == AdvertiseAttrs.of(.chat, muted: true))

    try await ourGroup(muted: true)
    try await stored()
    #expect(try await changed() == AdvertiseAttrs.of(.chat, muted: true))
  }

  @Test("a change to a conversation that is gone sends the closing advertise")
  func changeToAGoneConversation() async throws {
    #expect(try await changed() == AdvertiseAttrs.closing)
  }

  @Test("a change to a PENDING DIRECT row past the invite TTL sends the closing advertise")
  func changeToAnAgedOutPendingRow() async throws {
    try await stored(row(.direct, .pending, createdAt: Self.now - Self.ttl - 1))

    #expect(try await changed() == AdvertiseAttrs.closing)
  }

  @Test("a change to a conversation turning ACTIVE makes its DID class chat")
  func changeToAConversationTurningActive() async throws {
    try await stored(row(.direct, .active, createdAt: Self.now))

    #expect(try await changed() == AdvertiseAttrs.of(.chat))
  }

  // MARK: Not on Android

  @Test("should read the ACTIVE row first when our DID is on two rows of one type")
  func activeRowFirst() async throws {
    try await storage.conversations.insertConversations([
      row(.direct, .closed, id: "closed-row", createdAt: Self.now),
      row(.direct, .active, muted: true, id: "active-row", createdAt: Self.now - 1),
    ])

    #expect(try await listed(.conversation) == AdvertiseAttrs.of(.chat, muted: true))
  }

  @Test("should tell our DID from one that differs only in its normalisation")
  func comparesCodeUnits() async throws {
    // "e" with a combining accent is canonically equivalent to "é", but not the same code units
    let composed = "did:peer:2.Ez6LS\u{E9}"
    let decomposed = "did:peer:2.Ez6LSe\u{301}"
    try await stored(row(.direct, .active, ours: decomposed))

    #expect(try await reader.attributesFor(composed, request: .listed(.conversation)) == nil)
    #expect(
      try await reader.attributesFor(decomposed, request: .listed(.conversation))
        == AdvertiseAttrs.of(.chat))
  }

  // MARK: - Fixtures

  private func listed(_ source: ReceiveDidSource) async throws -> AdvertiseAttrs? {
    try await reader.attributesFor(Self.ourDID, request: .listed(source))
  }

  private func changed(_ reader: ReceiveDidAttributesReader? = nil) async throws -> AdvertiseAttrs?
  {
    try await (reader ?? self.reader).attributesFor(Self.ourDID, request: .changed)
  }

  /// Makes `records` the only direct and whistle rows: the ones stored before go.
  private func stored(_ records: ConversationRecord...) async throws {
    for type in [ConversationType.direct, .whistle] {
      for record in try await storage.conversations.getConversationsByType(type.rawValue) {
        try await storage.conversations.deleteConversation(record)
      }
    }
    try await storage.conversations.insertConversations(records)
  }

  /// Our group DID in `groupID`, whose conversation is muted or not.
  private func ourGroup(muted: Bool) async throws {
    try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupID, groupDid: Self.ourDID, displayName: "Alice", isSelf: true,
        addedAt: 0))
    try await storage.conversations.insertConversation(
      row(.group, .active, muted: muted, id: Self.groupID))
  }

  private func row(
    _ type: ConversationType,
    _ status: ConversationStatus,
    muted: Bool = false,
    hidden: Bool = false,
    id: String? = nil,
    createdAt: Int64 = 0,
    ours: String = ReceiveDidAttributesReaderTests.ourDID,
    peer: String = ReceiveDidAttributesReaderTests.peerDID
  ) -> ConversationRecord {
    conversationRecord(
      id: id ?? "conversation-\(type.rawValue)", type: type, status: status, name: "Peer",
      participants: [
        participant(ours, "Alice", isCurrentUser: true),
        participant(peer, "Peer", isCurrentUser: false),
      ], timestamp: createdAt, isMuted: muted, isHidden: hidden)
  }
}
