import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// A level the test can raise and lower while a migrator runs.
final class FlippableAnonymity: MaximumAnonymityRepository {
  private let level: OSAllocatedUnfairLock<Bool>

  init(isOn: Bool) { level = OSAllocatedUnfairLock(initialState: isOn) }

  var isOn: Bool {
    get { level.withLock { $0 } }
    set { level.withLock { $0 = newValue } }
  }

  func observe() -> AsyncStream<Bool> {
    let current = isOn
    return AsyncStream { $0.yield(current) }
  }
}

/// The move of the chats back from their mailboxes to the main account when the level falls below
/// Maximum: the rebind is packed from the mailbox and written on its link, the new DID is advertised
/// on the main socket first, and the mailbox closes only after the contact answered.
@Suite(.timeLimit(.minutes(1)))
struct MailboxMoveBackTests {
  static let day = Int64(86_400_000)
  static let peerOne = "did:peer:2.EzPeerOne"
  static let peerTwo = "did:peer:2.EzPeerTwo"
  static let boxOne = "did:peer:2.EzBoxOne"
  static let boxTwo = "did:peer:2.EzBoxTwo"

  let storage: TestDatabase
  let navia = FakeNaviaRepository()
  let channel = RecordingMailboxChannel()
  let level = FlippableAnonymity(isOn: false)
  let clock = OSAllocatedUnfairLock(initialState: Int64(1_000_000))
  let answered = OSAllocatedUnfairLock(initialState: Set<String>())
  let inCall = OSAllocatedUnfairLock(initialState: false)
  let events = OSAllocatedUnfairLock(initialState: Events())

  struct Events {
    var opened: [String] = []
    var funded: [String] = []
    var movesToWhenOpened: [String?] = []
    var closedMailboxes: [String] = []
    var closingAdvertises: [String] = []
    var removedKeys: [String] = []
    var marks: [String] = []
    var owed: [String] = []
  }

  init() async throws {
    storage = try TestDatabase()
    let minted = OSAllocatedUnfairLock(initialState: 0)
    navia.stub {
      $0.generateDID = { _, _ in
        let n = minted.withLock { value -> Int in
          value += 1
          return value
        }
        return .success("did:peer:2.EzMain\(n)")
      }
    }
    for (chat, box, peer, name) in [
      ("chat-1", Self.boxOne, Self.peerOne, "Ana"), ("chat-2", Self.boxTwo, Self.peerTwo, "Boris"),
    ] {
      try await storage.insert(
        conversationRecord(
          id: chat,
          participants: [
            participant(box, "", isCurrentUser: true),
            participant(peer, name, isCurrentUser: false),
          ]))
      try await store.insert(
        MailboxRecord(
          did: box, conversation: chat, wakeKey: Data(repeating: 7, count: 32), state: .active))
    }
  }

  private var store: MailboxStore { MailboxStore(database: storage.database) }

  private func migrator(
    lists: any RebindLists = NoRebindLists(), openDidAnswer: Bool = true,
    movesHeld: @escaping @Sendable () async -> Bool = { false }
  ) -> MailboxMigrator {
    let clock = clock
    let answered = answered
    let events = events
    let store = store
    let inCall = inCall
    return MailboxMigrator(
      anonymity: level, store: store, times: .passed(), conversationStore: storage.conversations,
      receiveDids: MintingReceiveDids(store: store), naviaRepository: navia, channel: channel,
      hasSession: { did, _ in answered.withLock { $0.contains(did) } },
      closeDid: { did in
        events.withLock { $0.closingAdvertises.append(did) }
        return true
      },
      moveMarks: { peer, old, via in
        events.withLock { $0.marks.append("\(peer) \(old) \(via ?? "main")") }
      },
      openDid: { did in
        let movesTo = try? await store.all().first { $0.movesTo == did }?.movesTo
        events.withLock {
          $0.opened.append(did)
          $0.movesToWhenOpened.append(movesTo)
        }
        return openDidAnswer
      },
      fundDid: { did in events.withLock { $0.funded.append(did) } },
      closeMailbox: { did in
        _ = try? await store.scheduleClose(did: did, at: 1)
        events.withLock { $0.closedMailboxes.append(did) }
      },
      removeKeys: { did in events.withLock { $0.removedKeys.append(did) } },
      inCall: { inCall.withLock { $0 } },
      oweResend: { ours, peer in events.withLock { $0.owed.append("\(ours) \(peer)") } },
      lists: lists, movesHeld: movesHeld, linkPair: .none(), firstWrites: .none(storage),
      groupMemberStore: storage.groupMembers, messageStore: storage.messages,
      groupLeaveOutboxStore: GroupLeaveOutboxStore(database: storage.database),
      transaction: GRDBTransactionRunner(database: storage.database),
      settleAdmin: { _ in },
      serviceEndpoint: { "https://mediator.example" }, mediatorDID: "did:peer:2.EzMediator",
      now: { clock.withLock { $0 } }, sleep: { _ in }, unit: { 1 - exp(-1.0) })
  }

  private func advance(_ millis: Int64) { clock.withLock { $0 += millis } }

  private func ourDid(of chat: String) async throws -> String? {
    try await storage.conversations.getConversationById(chat)
      .map { ConversationMapper.toDomainModel($0) }?.participants
      .first { $0.isCurrentUser }?.userId
  }

  /// Starts a move back of `chat-1` and returns the DID it moves to.
  private func startOne(_ migrator: MailboxMigrator) async throws -> String {
    await migrator.run()
    return try #require(try await store.all().compactMap(\.movesTo).first)
  }

  // MARK: A linked device

  @Test("a tablet's DID made under the mailbox is taken under the root the chat moved back to")
  func reportAfterTheMoveBack() async throws {
    let tablet = try await LinkedTablet.link(to: storage)
    let migrator = migrator(lists: tablet.lists)
    let newDid = try await startOne(migrator)
    let old = try #require(channel.rotations.first).mailboxDid
    let peer = old == Self.boxOne ? Self.peerOne : Self.peerTwo
    answered.withLock { _ = $0.insert(newDid) }
    await migrator.run()

    try await tablet.report(root: old, peer: peer)

    #expect(try await tablet.devices(of: newDid) == [LinkedTablet.did])
    #expect(try await tablet.isSentList(of: newDid))
    #expect(tablet.owed == [peer])
    #expect(tablet.released.isEmpty)
  }

  // MARK: Starting

  @Test(
    "a move back is recorded on the mailbox before anything is sent, the new DID is advertised, and the rebind leaves on the mailbox's own link"
  )
  func startsOnTheMailboxLink() async throws {
    await migrator().run()

    let rotation = try #require(channel.rotations.first)
    let row = try #require(try await store.get(did: rotation.mailboxDid))
    let newDid = try #require(row.movesTo)
    #expect(channel.rotations.count == 1)
    #expect(rotation.oldDid == rotation.mailboxDid)
    #expect(row.rebindSentAt > 0)
    #expect(events.withLock { $0.opened } == [newDid])
    // The row named the new DID when it was advertised, so a frame sent before that was never possible
    #expect(events.withLock { $0.movesToWhenOpened } == [newDid])
    // Nothing is written on the main account's DID, and the chat still speaks from the mailbox
    #expect(!channel.rotations.contains { $0.mailboxDid == newDid })
    #expect(
      try await ourDid(of: rotation.oldDid == Self.boxOne ? "chat-1" : "chat-2") == rotation.oldDid)
  }

  @Test("a rebind the mediator took nowhere undoes the move and forgets its new DID")
  func undoesWhenNothingWasTaken() async throws {
    channel.refused.withLock { $0 = [Self.peerOne, Self.peerTwo] }

    await migrator().run()

    let rows = try await store.all()
    #expect(rows.allSatisfy { $0.movesTo == nil && $0.rebindSentAt == 0 })
    let newDid = try #require(events.withLock { $0.opened.first })
    #expect(events.withLock { $0.removedKeys } == [newDid])
    #expect(events.withLock { $0.closingAdvertises } == [newDid])
  }

  @Test("a link that does not come up costs no new DID, no advertise and no fund")
  func linkDownSpendsNothing() async throws {
    channel.linkComes.withLock { $0 = false }
    let minted = OSAllocatedUnfairLock(initialState: 0)
    navia.stub {
      $0.generateDID = { _, _ in
        minted.withLock { $0 += 1 }
        return .success("did:peer:2.EzMainNever")
      }
    }

    await migrator().run()

    #expect(minted.withLock { $0 } == 0)
    #expect(events.withLock { $0.opened }.isEmpty && events.withLock { $0.funded }.isEmpty)
    #expect(channel.rotations.isEmpty)
    #expect(try await store.all().allSatisfy { $0.movesTo == nil })
  }

  @Test("the new DID is funded once a rebind was taken, never for one the mediator refused")
  func fundsAfterTheAck() async throws {
    channel.refused.withLock { $0 = [Self.peerOne, Self.peerTwo] }
    await migrator().run()
    #expect(events.withLock { $0.opened }.count == 1)
    #expect(events.withLock { $0.funded }.isEmpty)

    channel.refused.withLock { $0 = [] }
    await migrator().run()
    let newDid = try #require(try await store.all().compactMap(\.movesTo).first)
    #expect(events.withLock { $0.funded } == [newDid])
  }

  @Test("no chat moves back while the moves are held")
  func heldMovesNothingBack() async {
    let held = OSAllocatedUnfairLock(initialState: true)
    let migrator = migrator(movesHeld: { held.withLock { $0 } })

    await migrator.run()
    #expect(channel.rotations.isEmpty)

    held.withLock { $0 = false }
    await migrator.run()
    #expect(channel.rotations.count == 1)
  }

  @Test("closing the mailbox of a confirmed move back ends the move in the same statement")
  func closeEndsTheMoveAtOnce() async throws {
    try await store.bindMoveBack(did: Self.boxOne, newDid: "did:peer:2.EzNew")
    try await store.recordRebindSent(did: Self.boxOne, at: 5)
    try await store.confirmMoveBack(did: Self.boxOne, closeOldAt: 6, confirmedAt: 7)

    try await store.scheduleClose(did: Self.boxOne, at: 99)

    let row = try #require(try await store.get(did: Self.boxOne))
    #expect(row.state == .closed && row.closeAt == 99)
    #expect(row.movesTo == nil && row.rebindSentAt == 0)
    #expect(row.confirmedAt == 0 && row.closeOldAt == 0)
  }

  @Test("no move starts while a call is engaged, and one starts when it is over")
  func noMoveDuringACall() async throws {
    inCall.withLock { $0 = true }
    await migrator().run()
    #expect(channel.rotations.isEmpty)

    inCall.withLock { $0 = false }
    await migrator().run()
    #expect(channel.rotations.count == 1)
  }

  @Test("at Maximum a chat on a mailbox does not move back")
  func nothingMovesBackAtMaximum() async throws {
    level.isOn = true

    await migrator().run()

    #expect(channel.rotations.isEmpty)
  }

  @Test("one chat moves per gap, and each direction keeps its own due time")
  func gapsAreKeptPerDirection() async throws {
    let migrator = migrator()
    await migrator.run()
    await migrator.run()
    #expect(channel.rotations.count == 1)

    // A pass at Maximum ends the wait drawn for the way back: a gap is drawn anew after it
    let past = AppConstants.Mailbox.moveBackGapMax.wholeMilliseconds + 1
    advance(past)
    level.isOn = true
    await migrator.run()
    level.isOn = false
    await migrator.run()
    #expect(Set(channel.rotations.map(\.mailboxDid)).count == 1)
    advance(past)
    await migrator.run()
    #expect(Set(channel.rotations.map(\.mailboxDid)).count == 2)
  }

  @Test(
    "the gap before the next move back averages an hour over the chats left, within 30 seconds and 5 minutes",
    arguments: [
      (1, Duration.seconds(300)), (12, .seconds(300)), (60, .seconds(60)), (120, .seconds(30)),
      (5_000, .seconds(30)),
    ])
  func gapMean(chatsLeft: Int, expected: Duration) {
    let gap = MailboxMigrator.gapBack(chatsLeft: chatsLeft, unit: 1 - exp(-1.0))
    #expect(abs(gap.wholeMilliseconds - expected.wholeMilliseconds) <= 1)
  }

  @Test("a draw near zero never gives a gap under 30 seconds")
  func gapHasAFloor() {
    #expect(MailboxMigrator.gapBack(chatsLeft: 10, unit: 0) == .seconds(30))
  }

  // MARK: Confirming and closing

  @Test(
    "the answer moves the chat onto the new DID, the marks to the main socket and owes the resend; the mailbox stays until its close is due"
  )
  func confirmsAndClosesLater() async throws {
    let migrator = migrator()
    let newDid = try await startOne(migrator)
    let box = try #require(try await store.all().first { $0.movesTo == newDid })
    let chat = box.did == Self.boxOne ? "chat-1" : "chat-2"
    let peer = box.did == Self.boxOne ? Self.peerOne : Self.peerTwo
    try await storage.store(message("sent", in: chat, from: box.did, at: 2_000, status: .delivered))

    answered.withLock { _ = $0.insert(newDid) }
    await migrator.onArrival(ourDid: newDid, peerDid: peer)

    #expect(try await ourDid(of: chat) == newDid)
    #expect(try await storage.messages.getMessageById("sent")?.senderId == newDid)
    #expect(events.withLock { $0.marks } == ["\(peer) \(box.did) main"])
    #expect(events.withLock { $0.owed } == ["\(newDid) \(peer)"])
    let leaving = try #require(try await store.get(did: box.did))
    #expect(leaving.state == .active)
    #expect(leaving.confirmedAt > 0 && leaving.closeOldAt > clock.withLock { $0 })
    // The chat no longer runs on it, but its wake key stays registered until it is closed
    #expect(try await store.get(conversation: chat) == nil)
    #expect(try await store.runsOnMailbox(conversation: chat) == false)
    #expect(try await observedWakeKeys().count == 2)
    #expect(events.withLock { $0.closedMailboxes }.isEmpty)

    advance(AppConstants.Mailbox.rotationCloseMax.wholeMilliseconds + 1)
    await migrator.run()
    #expect(events.withLock { $0.closedMailboxes } == [box.did])
    #expect(try await store.get(did: box.did)?.movesTo == nil)
  }

  private func observedWakeKeys() async throws -> [Data] {
    for try await keys in store.observeWakeKeys() { return keys.map(\.key) }
    return []
  }

  @Test("the mailbox is not closed while something is still owed from it")
  func closeWaitsForOwedFrames() async throws {
    let owes = OSAllocatedUnfairLock(initialState: true)
    let clock = clock
    let answered = answered
    let store = store
    let migrator = MailboxMigrator(
      anonymity: level, store: store, times: .passed(), conversationStore: storage.conversations,
      receiveDids: MintingReceiveDids(store: store), naviaRepository: navia, channel: channel,
      hasSession: { did, _ in answered.withLock { $0.contains(did) } }, closeDid: { _ in true },
      owesFrames: { _ in owes.withLock { $0 } },
      closeMailbox: { [events, store] did in
        _ = try? await store.scheduleClose(did: did, at: 1)
        events.withLock { $0.closedMailboxes.append(did) }
      },
      linkPair: .none(), firstWrites: .none(storage), groupMemberStore: storage.groupMembers,
      messageStore: storage.messages,
      groupLeaveOutboxStore: GroupLeaveOutboxStore(database: storage.database),
      transaction: GRDBTransactionRunner(database: storage.database),
      settleAdmin: { _ in },
      serviceEndpoint: { "https://mediator.example" }, mediatorDID: "did:peer:2.EzMediator",
      now: { clock.withLock { $0 } }, sleep: { _ in }, unit: { 0.5 })
    let newDid = try await startOne(migrator)
    answered.withLock { _ = $0.insert(newDid) }
    await migrator.run()
    advance(AppConstants.Mailbox.rotationCloseMax.wholeMilliseconds + 1)

    await migrator.run()
    #expect(events.withLock { $0.closedMailboxes }.isEmpty)

    owes.withLock { $0 = false }
    await migrator.run()
    #expect(events.withLock { $0.closedMailboxes }.count == 1)
  }

  @Test("a move back starts from zero stamps, even on a row that finished a move onto a mailbox")
  func staleStampsAreZeroed() async throws {
    try await store.insert(
      MailboxRecord(
        did: "did:peer:2.EzFinished", conversation: nil, wakeKey: Data(repeating: 3, count: 32),
        state: .active, rebindSentAt: 5, confirmedAt: 6, closeOldAt: 7))

    #expect(
      try await store.bindMoveBack(did: "did:peer:2.EzFinished", newDid: "did:peer:2.EzNew") == 1)

    let row = try #require(try await store.get(did: "did:peer:2.EzFinished"))
    #expect(row.movesTo == "did:peer:2.EzNew")
    #expect(row.rebindSentAt == 0 && row.confirmedAt == 0 && row.closeOldAt == 0)
  }

  @Test("a row with a move in flight takes no second one")
  func oneMoveAtATime() async throws {
    try await store.insert(
      MailboxRecord(
        did: "did:peer:2.EzForward", wakeKey: Data(repeating: 3, count: 32), state: .active,
        oldDid: "did:peer:2.EzOld"))
    #expect(
      try await store.bindMoveBack(did: "did:peer:2.EzForward", newDid: "did:peer:2.EzNew") == 0)

    #expect(try await store.bindMoveBack(did: Self.boxOne, newDid: "did:peer:2.EzNew") == 1)
    #expect(try await store.bindMoveBack(did: Self.boxOne, newDid: "did:peer:2.EzOther") == 0)
  }

  @Test("the mailboxes to move back are those of active chats with no move under way")
  func eligibleMailboxes() async throws {
    try await storage.insert(
      conversationRecord(
        id: "pending-chat", status: .pending,
        participants: [
          participant("did:peer:2.EzP", "", isCurrentUser: true),
          participant("did:peer:2.EzPeerP", "P", isCurrentUser: false),
        ]))
    let others: [(String, String?, MailboxState, String?)] = [
      ("did:peer:2.EzPendingChat", "pending-chat", .active, nil),
      ("did:peer:2.EzReplacing", "chat-2", .active, "did:peer:2.EzOldOne"),
      ("did:peer:2.EzInvite", nil, .pending, nil),
    ]
    for (did, conversation, state, old) in others {
      try await store.insert(
        MailboxRecord(
          did: did, conversation: conversation, wakeKey: Data(repeating: 9, count: 32),
          state: state, oldDid: old))
    }

    let eligible = try await store.movableBack().map(\.mailboxDid)

    #expect(Set(eligible) == [Self.boxOne, Self.boxTwo])
  }

  // MARK: The level flips while moves are in flight

  @Test(
    "what becomes of an unanswered rebind: sent in its own direction, undone in the other, and given up only after the mediator no longer holds it",
    arguments: [
      (false, true, nil, MailboxMigrator.Fate.send),
      (false, true, 14, .send),
      (false, true, 13, .wait),
      (false, false, nil, .drop),
      (false, false, 34, .wait),
      (false, false, 35, .drop),
      (true, false, nil, .send),
      (true, false, 14, .send),
      (true, false, 13, .wait),
      (true, true, nil, .drop),
      (true, true, 34, .wait),
      (true, true, 35, .drop),
      // Sent "ahead" of the clock, which was set back since
      (false, true, -3, .send),
      (false, true, -1, .wait),
      (false, false, -3, .wait),
    ] as [(Bool, Bool, Int64?, MailboxMigrator.Fate)])
  func fate(isBack: Bool, atMaximum: Bool, sentDaysAgo: Int64?, expected: MailboxMigrator.Fate) {
    let now = 100 * Self.day
    let sentAt = sentDaysAgo.map { now - $0 * Self.day } ?? 0
    #expect(
      MailboxMigrator.fate(isBack: isBack, atMaximum: atMaximum, sentAt: sentAt, now: now)
        == expected)
  }

  @Test("a move back that was made and not sent is undone when the level rises")
  func unsentMoveBackIsUndoneAtMaximum() async throws {
    try await store.bindMoveBack(did: Self.boxOne, newDid: "did:peer:2.EzNew")
    level.isOn = true

    await migrator().run()

    #expect(try await store.get(did: Self.boxOne)?.movesTo == nil)
    #expect(events.withLock { $0.removedKeys } == ["did:peer:2.EzNew"])
    #expect(channel.rotations.isEmpty)
  }

  @Test("a move back that was sent is kept at Maximum for 35 days and undone after")
  func sentMoveBackIsNeverGivenUpEarly() async throws {
    let migrator = migrator()
    let newDid = try await startOne(migrator)
    level.isOn = true

    advance(34 * Self.day)
    await migrator.run()
    #expect(try await store.all().contains { $0.movesTo == newDid })
    #expect(channel.rotations.count == 1)

    advance(2 * Self.day)
    await migrator.run()
    #expect(try await store.all().allSatisfy { $0.movesTo == nil })
    #expect(events.withLock { $0.removedKeys } == [newDid])
  }

  @Test("a move back nobody answered is sent again after 14 days at a lower level")
  func silentMoveBackIsSentAgain() async throws {
    let migrator = migrator()
    let newDid = try await startOne(migrator)
    let before = channel.rotations.count

    advance(14 * Self.day)
    await migrator.run()

    #expect(channel.rotations.count > before)
    #expect(events.withLock { $0.opened }.filter { $0 == newDid }.count == 2)
  }

  @Test("a move onto a mailbox that was made and not sent is undone when the level falls")
  func unsentForwardMoveIsUndoneBelowMaximum() async throws {
    try await store.insert(
      MailboxRecord(did: "did:peer:2.EzNewBox", wakeKey: Data(repeating: 4, count: 32)))
    try await store.bindRotation(
      did: "did:peer:2.EzNewBox", conversation: "chat-1", oldDid: "did:peer:2.EzOldMain")

    await migrator().run()

    let row = try #require(try await store.get(did: "did:peer:2.EzNewBox"))
    #expect(row.oldDid == nil && row.conversation == nil)
  }

  @Test(
    "a direct chat that moved onto a mailbox has its old DID closed within minutes once the level falls"
  )
  func confirmedForwardMoveIsHastened() async throws {
    let box = "did:peer:2.EzNewBox"
    try await store.insert(
      MailboxRecord(
        did: box, conversation: "chat-1", wakeKey: Data(repeating: 4, count: 32), state: .active,
        oldDid: "did:peer:2.EzOldMain", rebindSentAt: 1, confirmedAt: 1,
        closeOldAt: clock.withLock { $0 } + 4 * Self.day))

    await migrator().run()

    let due = try #require(try await store.get(did: box)?.closeOldAt)
    #expect(due <= clock.withLock { $0 } + AppConstants.Mailbox.moveBackHastenMax.wholeMilliseconds)
  }

  // MARK: Crossing

  @Test("our move back that crossed the contact's is given up, and its new DID is forgotten")
  func crossedMoveBackIsGivenUp() async throws {
    let migrator = migrator()
    let newDid = try await startOne(migrator)
    let row = try #require(try await store.all().first { $0.movesTo == newDid })
    let chat = try #require(row.conversation)

    #expect(
      await migrator.unanswered(conversationId: chat) == ChatMove(oldDid: row.did, newDid: newDid))
    await migrator.giveUp(conversationId: chat)

    #expect(await migrator.unanswered(conversationId: chat) == nil)
    #expect(try await store.get(did: row.did)?.movesTo == nil)
    #expect(events.withLock { $0.removedKeys } == [newDid])
    #expect(events.withLock { $0.closingAdvertises } == [newDid])
  }
}
