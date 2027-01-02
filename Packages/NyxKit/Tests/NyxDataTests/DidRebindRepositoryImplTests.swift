import Foundation
import NyxDomain
import NyxNavia
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The receiving half of a `did-rebind`: the peer of a direct chat moves to a new mailbox DID.
struct DidRebindRepositoryImplTests {
  static let conversationId = "direct-1"
  static let ourDid = "did:peer:2.EzOur"
  static let oldDid = "did:peer:2.EzPeerOld"
  static let newDid = "did:peer:2.EzPeerNew"
  static let mediatorDid = "did:peer:2.EzMediator"

  let storage: TestDatabase
  let navia = FakeNaviaRepository()

  init() throws {
    storage = try TestDatabase()
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, alongside in
        do { try await alongside() } catch { return .error(.generalError(message: "no")) }
        return .success(())
      }
    }
  }

  private let forgotten = OSAllocatedUnfairLock(initialState: [String]())
  private let followed = OSAllocatedUnfairLock(initialState: [String]())
  private let backupMarks = OSAllocatedUnfairLock(initialState: 0)
  private let settled = OSAllocatedUnfairLock(initialState: [String]())
  private let readvertised = OSAllocatedUnfairLock(initialState: [String]())

  private struct PendingMove: GroupMoveLeave {
    let ends: [String]
    func ownMoveEnds(groupId: String) async -> [String] { ends }
    func beforeLeave(groupId: String) async {}
    func leaveRoutes(groupId: String, ourDid: String, recipients: [String]) async
      -> [String: [GroupLeaveRoute]]
    { [:] }
  }

  /// What the receiving half did, in order: "apply" for the ratchet rebind, "give up" for our move.
  private let events = OSAllocatedUnfairLock(initialState: [String]())

  private struct UnansweredMove: ChatMoves {
    let move: ChatMove
    let events: OSAllocatedUnfairLock<[String]>
    func holdingMoves(_ body: @Sendable () async throws -> Void) async throws { try await body() }
    func unanswered(conversationId: String) async -> ChatMove? { move }
    func giveUp(conversationId: String) async { events.withLock { $0.append("give up") } }
  }

  /// Our own move is confirmed by the contact's first frame on the new DID while the rebind waits
  /// for the lock of the moves: `confirm` runs as the lock is taken and before the body.
  private struct ConfirmingMove: ChatMoves {
    let confirm: @Sendable () async throws -> Void
    func holdingMoves(_ body: @Sendable () async throws -> Void) async throws {
      try await confirm()
      try await body()
    }
    func unanswered(conversationId: String) async -> ChatMove? { nil }
    func giveUp(conversationId: String) async {}
  }

  private var repository: DidRebindRepositoryImpl { repository(moves: nil) }

  private func repository(
    moves: PendingMove?, chatMove: (any ChatMoves)? = nil,
    failingFollow: (any Error)? = nil, intake: DeviceListIntake? = nil
  ) -> DidRebindRepositoryImpl {
    let groupMoves: (@Sendable () -> any GroupMoveLeave)? = moves.map { move in
      { @Sendable () -> any GroupMoveLeave in move }
    }
    let ours: any ChatMoves = chatMove ?? NoChatMoves()
    let chatMoves: @Sendable () -> any ChatMoves = { ours }
    return DidRebindRepositoryImpl(
      naviaRepository: navia, conversationStore: storage.conversations,
      messageStore: storage.messages, contactStore: storage.contacts,
      groupMemberStore: storage.groupMembers,
      groupInviteStore: GroupInviteStore(database: storage.database),
      mediatorDidRepository: FakeMediatorDidRepository(),
      mediatorDID: Self.mediatorDid,
      forgetMarks: { [forgotten] did in forgotten.withLock { $0.append(did) } },
      followDevices: { [followed] ours, old, new, list in
        if let failingFollow { throw failingFollow }
        try await intake?.applyRebound(ourDid: ours, oldRoot: old, newRoot: new, list: list)
        followed.withLock {
          $0.append("\(ours) \(old) \(new) \(list.map { "\($0.count)" } ?? "-")")
        }
      }, groupMoves: groupMoves, chatMoves: chatMoves,
      readvertise: { [readvertised] did in readvertised.withLock { $0.append(did) } },
      backupOutdated: { [backupMarks] in backupMarks.withLock { $0 += 1 } },
      settleAdmin: { [settled] groupId in settled.withLock { $0.append(groupId) } })
  }

  private func givenDirectChat(ours: String = DidRebindRepositoryImplTests.ourDid) async throws {
    try await storage.conversations.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.conversationId, name: "Ana",
          participants: [
            Participant(
              userId: ours, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
              isCurrentUser: true),
            Participant(
              userId: Self.oldDid, displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
              isCurrentUser: false),
          ],
          lastMessage: nil, unreadCount: 0, isPinned: false, mutedUntil: nil, createdAt: 0,
          updatedAt: 0, type: .direct, status: .active, avatarUrl: nil, orgId: nil)))
  }

  private func peerDid() async throws -> String? {
    try await storage.conversations.getConversationById(Self.conversationId)
      .map { ConversationMapper.toDomainModel($0) }?.participants
      .first { !$0.isCurrentUser }?.userId
  }

  private func rebind(
    rk: JSONValue?, to: String = DidRebindRepositoryImplTests.ourDid, devices: Data? = nil
  ) -> String {
    var message = JSONObject()
    message.put("id", "rebind-1")
    message.put("type", DIDCommType.didRebind.rawValue)
    message.put("from", Self.oldDid)
    message.put("to", JSONArray([to]))
    message.put(InboundChannel.fieldChannel, InboundChannel.ratchet)
    message.put(InboundChannel.fieldCreatedTime, Int64(1_700_000_000))
    var body = JSONObject()
    body.put("did", Self.newDid)
    if let rk { body["rk"] = rk }
    if let devices { body.put("devices", Base64Url.encode(devices)) }
    message["body"] = .object(body)
    return message.serialized() ?? ""
  }

  @Test("the contact's participant keeps the DID it moved away from and the time of its move")
  func keepsTheFormerDid() async throws {
    try await givenDirectChat()

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    let record = try #require(
      try await storage.conversations.getConversationById(Self.conversationId))
    let contact = try #require(
      ConversationMapper.toDomainModel(record).participants.first { !$0.isCurrentUser })
    #expect(contact.userId == Self.newDid)
    #expect(contact.formerDid == Self.oldDid)
    #expect(contact.formerUntil == 1_700_000_000_000)
  }

  @Test("a contact cannot move to a DID another contact moved away from")
  func refusesAFormerDidOfAnotherChat() async throws {
    try await givenDirectChat()
    var other = participant("did:peer:2.EzBranko", "Branko", isCurrentUser: false)
    other.formerDid = Self.newDid
    try await storage.insert(
      conversationRecord(
        id: "direct-2",
        participants: [participant("did:peer:2.EzOurOther", "", isCurrentUser: true), other]))

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    #expect(rebindCalls().isEmpty)
    #expect(try await peerDid() == Self.oldDid)
  }

  private func rebindCalls() -> [FakeNaviaRepository.Call] {
    navia.calls.filter { if case .rebindRatchetPeer = $0 { true } else { false } }
  }

  @Test("a bundle with the ML-KEM prekey starts the new session and moves the chat")
  func movesTheChatWithAWholeBundle() async throws {
    try await givenDirectChat()
    try await storage.conversations.setContactPicture(
      conversationId: Self.conversationId, jpeg: Data([0xFF, 0xD8, 0xFF, 1]), now: 1)

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    #expect(
      rebindCalls() == [
        .rebindRatchetPeer(
          ourDid: Self.ourDid, oldPeerDid: Self.oldDid, newPeerDid: Self.newDid,
          bundle: testInviterBundle)
      ])
    #expect(try await peerDid() == Self.newDid)
    // The peer's old DID is closed, so no renewal puts a mark on it
    #expect(forgotten.withLock { $0 } == [Self.oldDid])
    // Our picture of them is the chat's, so it stays through their move
    #expect(
      try await storage.conversations.contactPictureJpeg(conversationId: Self.conversationId)
        != nil)
  }

  @Test(
    "once a chat move is applied our DID is advertised again, and a dropped rebind advertises nothing"
  )
  func advertisesOurDidAfterAMove() async throws {
    try await givenDirectChat()
    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded()), to: "did:peer:2.EzStranger"))
    #expect(readvertised.withLock { $0 }.isEmpty)
    #expect(backupMarks.withLock { $0 } == 0)

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    #expect(readvertised.withLock { $0 } == [Self.ourDid])
    #expect(backupMarks.withLock { $0 } == 1)
  }

  @Test("a contact's move keeps the group member they are tied to by the new DID")
  func keepsTheGroupLinkOfAContact() async throws {
    try await givenDirectChat()
    let invites = GroupInviteStore(database: storage.database)
    try await invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-1", groupId: "group-1", inviteePairwiseDid: Self.oldDid,
        inviterGroupDid: "did:peer:2.EzOurGroup", nonce: "nonce-1", contactName: "Ana",
        createdAt: 1, status: "ACCEPTED", accepterGroupDid: "did:peer:2.EzAnaGroup"))

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    let contacts = try await firstValue(of: storage.conversations.observeMemberContacts())
    #expect(contacts["did:peer:2.EzAnaGroup"]?.chatId == Self.conversationId)
  }

  @Test("the device list a rebind carries goes to the devices once the chat has moved")
  func handsTheDeviceListOn() async throws {
    try await givenDirectChat()

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded()), devices: Data([1, 2, 3])))

    #expect(followed.withLock { $0 } == ["\(Self.ourDid) \(Self.oldDid) \(Self.newDid) 3"])
  }

  @Test("a device list that cannot be kept fails the rebind, which is then not acknowledged")
  func listThatCannotBeKeptFails() async throws {
    try await givenDirectChat()

    await #expect(throws: RatchetSessionNotStartedError.self) {
      try await repository(moves: nil, failingFollow: NyxDatabaseError.closed).applyDidRebind(
        messageJson: rebind(rk: .object(testInviterBundle.encoded()), devices: Data([1])))
    }
  }

  @Test("a rebind run while Navia is closed moves nothing, and the next run applies its list")
  func listWaitsForNavia() async throws {
    try await givenDirectChat()
    let phone = "did:peer:2.EzPeerPhone"
    try await storage.listDevices(Self.oldDid, [phone])
    let verifier = FakeDeviceVerifier()
    let list = FakeDeviceVerifier.blob(root: Self.newDid, version: 2)
    verifier.accepts(
      list, as: VerifiedDevices(version: 2, rootDid: Self.newDid, devices: [], tag: "tag2"))
    let isOpen = OSAllocatedUnfairLock(initialState: false)
    let intake = DeviceListIntake(
      store: storage.deviceStore, ratchet: storage.ratchet,
      peers: StoreRatchetPeerDirectory(
        conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
        groupInviteStore: GroupInviteStore(database: storage.database),
        messageStore: storage.messages, contactStore: storage.contacts,
        deviceStore: storage.deviceStore, history: FixedRestoredHistory(nil),
        devices: storage.devices),
      verify: { blob, root in
        guard isOpen.withLock({ $0 }) else { throw NaviaClosedError() }
        return try await verifier.verify(blob, root: root)
      })
    let transaction = GRDBTransactionRunner(database: storage.database)
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, alongside in
        do { try await transaction { try await alongside() } } catch {
          return .error(.generalError(message: "no"))
        }
        return .success(())
      }
    }
    let frame = rebind(rk: .object(testInviterBundle.encoded()), devices: list)

    await #expect(throws: RatchetSessionNotStartedError.self) {
      try await repository(moves: nil, intake: intake).applyDidRebind(messageJson: frame)
    }
    #expect(try await peerDid() == Self.oldDid)
    #expect(try await storage.devices.peerDevices(Self.oldDid) == [phone])

    isOpen.withLock { $0 = true }
    try await repository(moves: nil, intake: intake).applyDidRebind(messageJson: frame)

    #expect(try await peerDid() == Self.newDid)
    #expect(try await storage.deviceStore.list(root: Self.newDid)?.tag == "tag2")
    #expect(try await storage.deviceStore.device(phone)?.retiredAt != nil)
  }

  @Test("a busy database under the move is thrown as itself, so the frame is not counted against")
  func busyDatabaseIsThrown() async throws {
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, _ in
        .error(.generalError(message: "no", cause: DatabaseBusyError()))
      }
    }
    try await givenDirectChat()
    await #expect(throws: DatabaseBusyError.self) {
      try await repository.applyDidRebind(
        messageJson: rebind(rk: .object(testInviterBundle.encoded())))
    }

    try await storage.conversations.deleteConversationById(Self.conversationId)
    try await givenGroup()
    await #expect(throws: DatabaseBusyError.self) {
      try await repository.applyDidRebind(
        messageJson: rebind(rk: .object(testInviterBundle.encoded())))
    }
  }

  @Test("a rebind with no list still tells the devices, so those of the old root are retired")
  func handsOnNoList() async throws {
    try await givenDirectChat()

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    #expect(followed.withLock { $0 } == ["\(Self.ourDid) \(Self.oldDid) \(Self.newDid) -"])
  }

  @Test(
    "a bundle without the ML-KEM prekey is refused, with no session and no move",
    arguments: [
      JSONValue.object(
        JSONObject([
          "ik": .string(Data(repeating: 1, count: 32).base64EncodedString()),
          "otk": .string(Data(repeating: 2, count: 32).base64EncodedString()),
        ])),
      JSONValue.null,
    ])
  func refusesABundleWithoutThePostQuantumPrekey(rk: JSONValue) async throws {
    try await givenDirectChat()

    try await repository.applyDidRebind(messageJson: rebind(rk: rk))

    #expect(rebindCalls().isEmpty)
    #expect(try await peerDid() == Self.oldDid)
  }

  static let groupId = "group-1"

  private func givenGroup() async throws {
    try await storage.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Group",
        participants: [
          Participant(
            userId: Self.ourDid, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
            isCurrentUser: true),
          Participant(
            userId: Self.oldDid, displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
            isCurrentUser: false),
        ]))
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.ourDid, displayName: "Me", isSelf: true, addedAt: 0))
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.oldDid, displayName: "Ana", addedAt: 0))
  }

  @Test(
    "a group member's move files the row under the new DID and keeps the old one as a retired tombstone"
  )
  func movesAGroupMember() async throws {
    try await givenGroup()

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    #expect(rebindCalls().count == 1)
    let moved = try await storage.groupMembers.getMember(
      groupId: Self.groupId, groupDid: Self.newDid)
    #expect(moved?.leftAt == nil)
    let retired = try await storage.groupMembers.getMember(
      groupId: Self.groupId, groupDid: Self.oldDid)
    #expect(retired?.leftReason == GroupMemberLeftReason.moved.rawValue)
    let participants = try await storage.conversations.getConversationById(Self.groupId)
      .map { ConversationMapper.toDomainModel($0) }?.participants.map(\.userId)
    #expect(participants == [Self.ourDid, Self.newDid])
    // A leave may have named the new DID before the move came
    #expect(settled.withLock { $0 } == [Self.groupId])
  }

  @Test("a replay of a group member's move finds the old DID retired and changes nothing")
  func ignoresAReplayedGroupMove() async throws {
    try await givenGroup()
    let frame = rebind(rk: .object(testInviterBundle.encoded()))

    try await repository.applyDidRebind(messageJson: frame)
    try await repository.applyDidRebind(messageJson: frame)

    #expect(rebindCalls().count == 1)
  }

  @Test("a rebind that came through a device DID changes nothing")
  func refusesARebindViaADevice() async throws {
    try await givenDirectChat()
    var message = try JSONObject(
      parsing: rebind(rk: .object(testInviterBundle.encoded())))
    message.put("via", "did:peer:2.EzDevice")

    try await repository.applyDidRebind(messageJson: message.serialized() ?? "")

    #expect(rebindCalls().isEmpty)
    #expect(try await peerDid() == Self.oldDid)
  }

  @Test("a rebind from a DID that is not the chat's peer changes nothing")
  func refusesAStranger() async throws {
    try await givenDirectChat()
    var message = try JSONObject(
      parsing: rebind(rk: .object(testInviterBundle.encoded())))
    message.put("from", "did:peer:2.EzStranger")

    try await repository.applyDidRebind(messageJson: message.serialized() ?? "")

    #expect(rebindCalls().isEmpty)
    #expect(try await peerDid() == Self.oldDid)
  }

  @Test(
    "when both ends moved at once, the end whose old DID sorts first keeps its move and the other takes the contact's first",
    arguments: [("did:peer:2.EzOur", true), ("did:peer:2.EzZed", false)])
  func crossedMoves(ours: String, keepsOwn: Bool) async throws {
    // The contact's old DID sorts after the first and before the second
    try await givenDirectChat(ours: ours)
    let events = events
    navia.stub { stubs in
      stubs.rebindRatchetPeer = { _, _, _, _, alongside in
        try? await alongside()
        events.withLock { $0.append("apply") }
        return .success(())
      }
    }
    let move = UnansweredMove(
      move: ChatMove(oldDid: ours, newDid: "did:peer:2.EzOurNew"), events: events)

    try await repository(moves: nil, chatMove: move).applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded()), to: ours))

    #expect(events.withLock { $0 } == (keepsOwn ? [] : ["apply", "give up"]))
    #expect(try await peerDid() == (keepsOwn ? Self.oldDid : Self.newDid))
  }

  @Test(
    "a rebind to our new DID that waits for the lock of the moves sees the chat our own confirm moved"
  )
  func readsTheChatInsideTheLock() async throws {
    try await givenDirectChat()
    let newOurs = "did:peer:2.EzOurNew"
    let storage = storage
    let confirming = ConfirmingMove {
      let current = try #require(
        try await storage.conversations.getConversationById(Self.conversationId)
          .map { ConversationMapper.toDomainModel($0) })
      let moved = current.participants.map { participant in
        var participant = participant
        if participant.isCurrentUser { participant.userId = newOurs }
        return participant
      }
      try await storage.conversations.updateParticipants(
        conversationId: Self.conversationId,
        participants: ConversationMapper.serializeParticipants(moved))
    }

    try await repository(moves: nil, chatMove: confirming).applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded()), to: newOurs))

    #expect(rebindCalls().count == 1)
    #expect(try await peerDid() == Self.newDid)
  }

  @Test(
    "a contact who took our move before we saw their answer moves on through our new DID, and our move stays"
  )
  func takesAMoveToOurNewDid() async throws {
    try await givenDirectChat()
    let move = UnansweredMove(
      move: ChatMove(oldDid: Self.ourDid, newDid: "did:peer:2.EzOurNew"), events: events)

    try await repository(moves: nil, chatMove: move).applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded()), to: "did:peer:2.EzOurNew"))

    #expect(events.withLock { $0 }.isEmpty)
    #expect(
      rebindCalls() == [
        .rebindRatchetPeer(
          ourDid: "did:peer:2.EzOurNew", oldPeerDid: Self.oldDid, newPeerDid: Self.newDid,
          bundle: testInviterBundle)
      ])
    #expect(try await peerDid() == Self.newDid)
  }

  @Test(
    "a move addressed to the new DID of our own pending move is taken, and one to a DID that is not ours is not"
  )
  func acceptsEitherEndOfOurOwnMove() async throws {
    try await givenGroup()
    let pending = PendingMove(ends: [Self.ourDid, "did:peer:2.EzOurNew"])
    let bundle = JSONValue.object(testInviterBundle.encoded())

    try await repository(moves: pending).applyDidRebind(
      messageJson: rebind(rk: bundle, to: "did:peer:2.EzStranger"))
    #expect(rebindCalls().isEmpty)

    try await repository(moves: pending).applyDidRebind(
      messageJson: rebind(rk: bundle, to: "did:peer:2.EzOurNew"))
    #expect(rebindCalls().count == 1)
  }

  @Test(
    "a roster that named the new DID first does not refuse the move: the old row only becomes the tombstone"
  )
  func rosterNamedTheNewDidFirst() async throws {
    try await givenGroup()
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.newDid, displayName: "Ana", addedAt: 0))

    try await repository.applyDidRebind(
      messageJson: rebind(rk: .object(testInviterBundle.encoded())))

    #expect(rebindCalls().count == 1)
    #expect(
      try await storage.groupMembers.getOtherMemberDids(groupId: Self.groupId) == [Self.newDid])
    let retired = try await storage.groupMembers.getMember(
      groupId: Self.groupId, groupDid: Self.oldDid)
    #expect(retired?.leftReason == GroupMemberLeftReason.moved.rawValue)
  }
}
