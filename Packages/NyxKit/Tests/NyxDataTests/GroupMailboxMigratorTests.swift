import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The move of an existing group onto a mailbox: the rebind goes to every member from the new
/// mailbox, the group moves once every member answered or two days passed, and the old group DID
/// is closed hours later.
@Suite(.timeLimit(.minutes(1)))
struct GroupMailboxMigratorTests {
  static let hour = Int64(3_600_000)
  static let day = 24 * hour
  static let groupId = "group-1"
  static let ourDid = "did:peer:2.EzOurGroup"
  static let ana = "did:peer:2.EzAna"
  static let boris = "did:peer:2.EzBoris"

  let storage: TestDatabase
  let minting: MintingReceiveDids
  let navia = FakeNaviaRepository()
  let channel = RecordingMailboxChannel()
  let clock = OSAllocatedUnfairLock(initialState: Int64(1_000_000))
  let answered = OSAllocatedUnfairLock(initialState: Set<String>())
  let closed = OSAllocatedUnfairLock(initialState: [String]())
  /// The groups whose admin the move asked to be looked for again.
  let settled = OSAllocatedUnfairLock(initialState: [String]())

  init() async throws {
    storage = try TestDatabase()
    minting = MintingReceiveDids(store: MailboxStore(database: storage.database))
    try await storage.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Group",
        participants: [
          participant(Self.ourDid, "", isCurrentUser: true),
          participant(Self.ana, "Ana", isCurrentUser: false),
          participant(Self.boris, "Boris", isCurrentUser: false),
        ]))
    for member in [
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.ourDid, displayName: "Me", isSelf: true, addedAt: 0),
      GroupMemberRecord(groupId: Self.groupId, groupDid: Self.ana, displayName: "Ana", addedAt: 0),
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.boris, displayName: "Boris", addedAt: 0),
    ] {
      _ = try await storage.groupMembers.insertMember(member)
    }
  }

  private var store: MailboxStore { MailboxStore(database: storage.database) }

  private func migrator(
    isOn: Bool = true, lists: any RebindLists = NoRebindLists(),
    moveMarks: @escaping @Sendable (String, String, String?) async -> Void = { _, _, _ in },
    oweResend: @escaping @Sendable (String, String) async -> Void = { _, _ in },
    owesFrames: @escaping @Sendable (String) async -> Bool = { _ in false },
    closeMailbox: @escaping @Sendable (String) async -> Void = { _ in }
  ) -> MailboxMigrator {
    let clock = clock
    let answered = answered
    let closed = closed
    return MailboxMigrator(
      anonymity: FixedAnonymity(isOn: isOn), store: store, times: .passed(),
      conversationStore: storage.conversations,
      receiveDids: minting, naviaRepository: navia, channel: channel,
      hasSession: { did, peer in answered.withLock { $0.contains(did + peer) } },
      closeDid: { did in
        closed.withLock { $0.append(did) }
        return true
      },
      owesFrames: owesFrames, moveMarks: moveMarks, closeMailbox: closeMailbox,
      oweResend: oweResend, lists: lists, linkPair: .none(), firstWrites: .none(storage),
      groupMemberStore: storage.groupMembers, messageStore: storage.messages,
      groupLeaveOutboxStore: GroupLeaveOutboxStore(database: storage.database),
      transaction: GRDBTransactionRunner(database: storage.database),
      settleAdmin: { [settled] id in settled.withLock { $0.append(id) } },
      serviceEndpoint: { "https://mediator.example" }, mediatorDID: "did:peer:2.EzMediator",
      now: { clock.withLock { $0 } }, sleep: { _ in }, unit: { 0.5 })
  }

  private func advance(_ millis: Int64) { clock.withLock { $0 += millis } }

  private func answer(_ mailbox: String, _ members: String...) {
    answered.withLock { for member in members { $0.insert(mailbox + member) } }
  }

  private func ourGroupDid() async throws -> String? {
    try await storage.groupMembers.getOurGroupDid(groupId: Self.groupId)
  }

  @Test(
    "the rebind goes to every member from the new mailbox, and the group stays on its DID until they answer"
  )
  func rebindsEveryMember() async throws {
    await migrator().run()

    let rotations = channel.rotations
    #expect(Set(rotations.map(\.to)) == [Self.ana, Self.boris])
    #expect(Set(rotations.map(\.mailboxDid)).count == 1)
    #expect(rotations.allSatisfy { $0.oldDid == Self.ourDid })
    #expect(try await ourGroupDid() == Self.ourDid)
  }

  @Test("the lists of a group that moved are sent once the move is stored")
  func sendsTheListsOfTheMove() async throws {
    let lists = RecordingRebindLists()
    let migrator = migrator(lists: lists)
    await migrator.run()
    let mailbox = try #require(channel.rotations.first).mailboxDid

    answer(mailbox, Self.ana, Self.boris)
    await migrator.run()

    #expect(
      lists.moves.withLock { $0 } == [
        "\(Self.ourDid) \(mailbox)", "settled \(mailbox)", "sent",
      ])
  }

  @Test(
    "below Maximum a group on a mailbox moves back: a rebind to each member from the mailbox's own link, and the mailbox is held while a member has no session on the new DID"
  )
  func movesBackToTheMainAccount() async throws {
    navia.stub { $0.generateDID = { _, _ in .success("did:peer:2.EzGroupMain") } }
    try await store.insert(
      MailboxRecord(
        did: Self.ourDid, conversation: Self.groupId, wakeKey: Data(repeating: 5, count: 32),
        state: .active))
    let boxes = OSAllocatedUnfairLock(initialState: [String]())
    let store = store
    let close: @Sendable (String) async -> Void = { did in
      _ = try? await store.scheduleClose(did: did, at: 1)
      boxes.withLock { $0.append(did) }
    }

    await migrator(isOn: false, closeMailbox: close).run()

    #expect(Set(channel.rotations.map(\.to)) == [Self.ana, Self.boris])
    #expect(
      channel.rotations.allSatisfy { $0.mailboxDid == Self.ourDid && $0.oldDid == Self.ourDid })
    #expect(try await store.get(did: Self.ourDid)?.movesTo == "did:peer:2.EzGroupMain")
    #expect(try await ourGroupDid() == Self.ourDid)

    answer("did:peer:2.EzGroupMain", Self.ana)
    await migrator(isOn: false, closeMailbox: close).run()
    #expect(try await ourGroupDid() == "did:peer:2.EzGroupMain")

    advance(AppConstants.Mailbox.groupRotationCloseMax.wholeMilliseconds + 1)
    await migrator(isOn: false, closeMailbox: close).run()
    #expect(boxes.withLock { $0 }.isEmpty)

    answer("did:peer:2.EzGroupMain", Self.boris)
    await migrator(isOn: false, closeMailbox: close).run()
    #expect(boxes.withLock { $0 } == [Self.ourDid])
    #expect(try await store.get(did: Self.ourDid)?.movesTo == nil)
  }

  @Test("a group and a chat wait for the gap between two moves, one at a time")
  func oneMoveAtATime() async throws {
    try await storage.insert(
      conversationRecord(
        id: "chat-1",
        participants: [
          participant("did:peer:2.EzOurChat", "", isCurrentUser: true),
          participant("did:peer:2.EzPeerChat", "Cene", isCurrentUser: false),
        ]))
    let migrator = migrator()

    await migrator.run()
    await migrator.run()
    #expect(Set(channel.rotations.map(\.mailboxDid)).count == 1)

    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds * 2)
    await migrator.run()
    #expect(Set(channel.rotations.map(\.mailboxDid)).count == 2)
  }

  @Test(
    "once every member answered the group moves, the old DID is retired, and it closes hours later, not before"
  )
  func movesAndClosesLater() async throws {
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana, Self.boris)

    await migrator().run()

    #expect(try await ourGroupDid() == mailbox)
    let retired = try await storage.groupMembers.getMember(
      groupId: Self.groupId, groupDid: Self.ourDid)
    #expect(retired?.leftReason == GroupMemberLeftReason.moved.rawValue)
    #expect(try await store.get(did: mailbox)?.state == .active)
    #expect(closed.withLock { $0 }.isEmpty)

    advance(AppConstants.Mailbox.groupRotationCloseMax.wholeMilliseconds + 1)
    await migrator().run()
    #expect(closed.withLock { $0 } == [Self.ourDid])
    #expect(try await store.get(did: mailbox)?.oldDid == nil)
  }

  @Test("a moved group is looked at for its admin again: a leave may have named our new DID")
  func movedGroupIsSettled() async throws {
    await migrator().run()
    #expect(settled.withLock { $0 }.isEmpty)
    answer(try #require(channel.rotations.first?.mailboxDid), Self.ana, Self.boris)

    await migrator().run()

    #expect(settled.withLock { $0 } == [Self.groupId])
  }

  @Test("the group moves as soon as the rebinds are sent, with no wait for a member who is offline")
  func movesWithoutWaitingForEveryMember() async throws {
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana)

    await migrator().run()

    #expect(try await ourGroupDid() == mailbox)
    #expect(try await store.get(did: mailbox)?.state == .active)
  }

  @Test("a member whose rebind is not taken does not stop the others, and does not hold the move")
  func partialSendStillMoves() async throws {
    channel.refused.withLock { $0 = [Self.ana] }

    await migrator().run()

    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    #expect(Set(channel.rotations.map(\.to)) == [Self.ana, Self.boris])
    #expect(try await store.get(did: mailbox)?.rebindSentAt ?? 0 > 0)
    await migrator().run()
    #expect(try await ourGroupDid() == mailbox)
  }

  @Test(
    "a member without a session on the new DID is sent the rebind again, on a backoff, and owed a resend once their session appears"
  )
  func retriesWhoDidNotAnswer() async throws {
    let owed = OSAllocatedUnfairLock(initialState: [String]())
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana)
    func make() -> MailboxMigrator {
      migrator(oweResend: { _, peer in owed.withLock { $0.append(peer) } })
    }
    await make().run()
    let afterMove = channel.rotations.count

    advance(Self.hour / 2)
    await make().run()
    #expect(channel.rotations.count == afterMove)

    advance(Self.hour)
    let retrying = make()
    await retrying.run()
    #expect(channel.rotations.suffix(channel.rotations.count - afterMove).map(\.to) == [Self.boris])

    answer(mailbox, Self.boris)
    await retrying.run()
    await retrying.run()
    #expect(owed.withLock { $0.filter { $0 == Self.boris }.count } == 1)
  }

  @Test("a retired DID resolves to where the member is now, and a removal by it finds them")
  func retiredDidResolvesToTheSuccessor() async throws {
    let store = storage.groupMembers
    let moved = "did:peer:2.EzAnaNew"
    try await store.moveDid(groupId: Self.groupId, from: Self.ana, to: moved, at: 5)

    #expect(try await store.currentDidOf(groupId: Self.groupId, did: Self.ana) == moved)
    #expect(try await store.currentDidOf(groupId: Self.groupId, did: moved) == moved)
    #expect(try await store.currentDidOf(groupId: Self.groupId, did: Self.boris) == Self.boris)
  }

  @Test(
    "a roster that named the new DID first leaves one current row and the old DID as a tombstone")
  func rosterNamedTheNewDidFirst() async throws {
    let store = storage.groupMembers
    let moved = "did:peer:2.EzAnaNew"
    _ = try await store.insertMember(
      GroupMemberRecord(groupId: Self.groupId, groupDid: moved, displayName: "Ana", addedAt: 0))

    try await store.moveDid(groupId: Self.groupId, from: Self.ana, to: moved, at: 5)

    #expect(
      try await store.getOtherMemberDids(groupId: Self.groupId).sorted()
        == [Self.boris, moved].sorted())
    #expect(
      try await store.getMember(groupId: Self.groupId, groupDid: Self.ana)?.leftReason == "MOVED")
  }

  @Test(
    "our own move hands the queued removals and the reactions over, and moves the marks of every member"
  )
  func confirmMovesWhatNamedTheOldDid() async throws {
    let marks = OSAllocatedUnfairLock(initialState: [String]())
    try await GroupRemoveOutboxStore(database: storage.database).enqueue([
      GroupRemoveOutboxRecord(
        groupId: Self.groupId, removedDid: Self.boris, recipientDid: Self.ana,
        ourGroupDid: Self.ourDid, queuedAt: 1)
    ])
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana, Self.boris)

    await migrator(moveMarks: { peer, _, _ in marks.withLock { $0.append(peer) } }).run()

    let queued = try await GroupRemoveOutboxStore(database: storage.database).getQueued(
      groupId: Self.groupId)
    #expect(queued.map(\.ourGroupDid) == [mailbox])
    #expect(Set(marks.withLock { $0 }) == [Self.ana, Self.boris])
  }

  @Test("a group left before it moved lets the new mailbox go and keeps its old DID")
  func leftGroupIsNotMoved() async throws {
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana, Self.boris)
    try await storage.groupMembers.deleteMemberByDid(groupId: Self.groupId, groupDid: Self.ourDid)

    await migrator().run()

    #expect(try await ourGroupDid() == nil)
    #expect(settled.withLock { $0 }.isEmpty)
    #expect(try await store.pendingRotations().isEmpty)
    #expect(try await store.get(did: mailbox)?.conversation == nil)
  }

  @Test("the old DID stays open for a member without a session, for up to 30 days, then closes")
  func oldDidHeldForAnOfflineMember() async throws {
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana)
    advance(2 * Self.day + 1)
    await migrator().run()
    #expect(try await ourGroupDid() == mailbox)

    advance(29 * Self.day)
    await migrator().run()
    #expect(closed.withLock { $0 }.isEmpty)

    advance(2 * Self.day)
    await migrator().run()
    #expect(closed.withLock { $0 } == [Self.ourDid])
  }

  @Test("a frame from a member who has not answered gets the rebind again, once a day")
  func rebindAgainOnArrival() async throws {
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana)
    advance(2 * Self.day + 1)
    let migrator = migrator()
    await migrator.run()
    let before = channel.rotations.count

    await migrator.onArrival(ourDid: Self.ourDid, peerDid: Self.boris)
    await migrator.onArrival(ourDid: Self.ourDid, peerDid: Self.boris)
    #expect(channel.rotations.count == before + 1)
    #expect(channel.rotations.last?.to == Self.boris)

    advance(Self.day + 1)
    await migrator.onArrival(ourDid: Self.ourDid, peerDid: Self.boris)
    #expect(channel.rotations.count == before + 2)
  }

  @Test(
    "a leave from a moving group goes from the new DID to who has a session, and from both to the rest, the second one later"
  )
  func leaveFromBothDids() async throws {
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    answer(mailbox, Self.ana)

    let routes = await migrator().leaveRoutes(
      groupId: Self.groupId, ourDid: Self.ourDid, recipients: [Self.ana, Self.boris])

    #expect(routes[Self.ana]?.map(\.did) == [mailbox])
    #expect(routes[Self.boris]?.map(\.did) == [Self.ourDid, mailbox])
    #expect(routes[Self.boris]?.first?.delay == 0)
    #expect(
      (routes[Self.boris]?.last?.delay ?? 0)
        >= AppConstants.Mailbox.groupLeaveGapMin.wholeMilliseconds)
    #expect(await migrator().ownMoveEnds(groupId: Self.groupId) == [Self.ourDid, mailbox])
  }

  @Test("a group left before it moved keeps the new mailbox while a leave is queued from it")
  func mailboxStaysForAQueuedLeave() async throws {
    await migrator().run()
    let mailbox = try #require(channel.rotations.first?.mailboxDid)
    try await GroupLeaveOutboxStore(database: storage.database).enqueue([
      GroupLeaveOutboxRecord(
        groupId: Self.groupId, recipientDid: Self.boris, ourGroupDid: mailbox, queuedAt: 1)
    ])
    try await storage.groupMembers.deleteMemberByDid(groupId: Self.groupId, groupDid: Self.ourDid)

    await migrator(owesFrames: { did in did == mailbox }).run()

    #expect(try await store.get(did: mailbox)?.conversation == Self.groupId)
  }
}
