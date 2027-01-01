import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The slow move of the 1:1 chats onto mailboxes: one chat per draw of an exponential gap, the old
/// DID left in place until the peer's first frame on the new one, a rebind sent again after 14 days.
@Suite(.timeLimit(.minutes(1)))
struct MailboxMigratorTests {
  static let day = Int64(86_400_000)
  static let peerOfOne = "did:peer:2.EzPeerOne"
  static let peerOfTwo = "did:peer:2.EzPeerTwo"
  static let ourOne = "did:peer:2.EzOurOne"
  static let ourTwo = "did:peer:2.EzOurTwo"

  let storage: TestDatabase
  /// One factory for every migrator of a test, as the database is: a restart mints no DID twice.
  let minting: MintingReceiveDids
  let navia = FakeNaviaRepository()
  let channel = RecordingMailboxChannel()
  let clock = OSAllocatedUnfairLock(initialState: Int64(1_000_000))
  let answered = OSAllocatedUnfairLock(initialState: Set<String>())

  init() async throws {
    storage = try TestDatabase()
    minting = MintingReceiveDids(store: MailboxStore(database: storage.database))
    try await storage.insert(
      conversationRecord(
        id: "chat-1",
        participants: [
          participant(Self.ourOne, "", isCurrentUser: true),
          participant(Self.peerOfOne, "Ana", isCurrentUser: false),
        ]),
      conversationRecord(
        id: "chat-2",
        participants: [
          participant(Self.ourTwo, "", isCurrentUser: true),
          participant(Self.peerOfTwo, "Boris", isCurrentUser: false),
        ]))
  }

  private var store: MailboxStore { MailboxStore(database: storage.database) }

  private let backupMarks = OSAllocatedUnfairLock(initialState: 0)

  private func migrator(
    on: Bool = true, lists: any RebindLists = NoRebindLists(),
    movesHeld: @escaping @Sendable () async -> Bool = { false },
    devicesPending: @escaping @Sendable () async -> Int = { 0 },
    mintDevice: @escaping @Sendable () async -> Void = {},
    mintDevices: @escaping @Sendable () async -> Int = { 0 }, isMain: Bool = true,
    linkedDevices: @escaping @Sendable (String) async -> [String] = { _ in [] },
    oweResend: @escaping @Sendable (String, String) async -> Void = { _, _ in },
    times: MailboxMoveTimes = .passed(), linkPair: LinkPairQuiet? = nil,
    closeUnnamed: @escaping @Sendable () async -> Void = {},
    unit: @escaping @Sendable () -> Double = { 1 - exp(-1.0) }
  ) -> MailboxMigrator {
    let clock = clock
    let answered = answered
    return MailboxMigrator(
      anonymity: FixedAnonymity(isOn: on), store: store, times: times,
      conversationStore: storage.conversations,
      receiveDids: minting, naviaRepository: navia, channel: channel,
      hasSession: { did, _ in answered.withLock { $0.contains(did) } }, closeDid: { _ in true },
      oweResend: oweResend, linkedDevices: linkedDevices, lists: lists,
      movesHeld: movesHeld,
      linkPair: linkPair ?? .none(), firstWrites: .none(storage),
      devicesPending: devicesPending,
      mintDevice: mintDevice, mintDevices: mintDevices, closeUnnamed: closeUnnamed,
      isMain: { isMain },
      backupOutdated: { [backupMarks] in backupMarks.withLock { $0 += 1 } },
      groupMemberStore: storage.groupMembers, messageStore: storage.messages,
      groupLeaveOutboxStore: GroupLeaveOutboxStore(database: storage.database),
      transaction: GRDBTransactionRunner(database: storage.database),
      settleAdmin: { _ in },
      serviceEndpoint: { "https://mediator.example" }, mediatorDID: "did:peer:2.EzMediator",
      now: { clock.withLock { $0 } }, sleep: { _ in }, unit: unit)
  }

  private func advance(_ millis: Int64) { clock.withLock { $0 += millis } }

  /// A look every 15 s for `seconds` of a session that stays open, or until `done`.
  private func stayOpen(
    _ migrator: MailboxMigrator, seconds: Int, until done: () -> Bool = { false }
  ) async {
    for _ in 0..<(seconds / 15) where !done() {
      advance(15_000)
      await migrator.run()
    }
  }

  /// The pair of a linked device whose link was last up `ago` before now.
  private func linkPair(upAgo ago: Int64, times: MailboxMoveTimes) -> LinkPairQuiet {
    let clock = clock
    return LinkPairQuiet(
      pairs: { ["did:mb:link"] }, lastUp: { _ in clock.withLock { $0 } - ago },
      hitPending: { _ in false }, times: times, anonymity: FixedAnonymity(isOn: true),
      now: { clock.withLock { $0 } }, draw: { $0.lowerBound })
  }

  private func ourDid(of chat: String) async throws -> String? {
    try await storage.conversations.getConversationById(chat)
      .map { ConversationMapper.toDomainModel($0) }?.participants
      .first { $0.isCurrentUser }?.userId
  }

  @Test(
    "the mean gap is 7 days over the chats left, kept between 30 minutes and 6 hours",
    arguments: [
      (1, Duration.seconds(21_600)), (28, .seconds(21_600)), (56, .seconds(10_800)),
      (336, .seconds(1_800)), (5_000, .seconds(1_800)),
    ])
  func gapMean(chatsLeft: Int, expected: Duration) {
    // A draw of exactly 1 (unit = 1 - 1/e) is the mean itself
    let gap = MailboxMigrator.gap(chatsLeft: chatsLeft, unit: 1 - exp(-1.0))
    #expect(abs(gap.wholeMilliseconds - expected.wholeMilliseconds) <= 1)
  }

  @Test("a start moves no chat before the time kept, and draws one when none is")
  func moveTimeKeptAcrossStarts() async throws {
    let times = MailboxMoveTimes.inMemory()
    let gap = AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1
    func moved() -> Int { Set(channel.rotations.map(\.mailboxDid)).count }

    await migrator(times: times).run()
    #expect(moved() == 0)

    advance(gap)
    await migrator(times: times).run()
    #expect(moved() == 1)
    // A start right after a move waits out what is left of its gap
    await migrator(times: times).run()
    #expect(moved() == 1)

    advance(gap)
    await migrator(times: times).run()
    #expect(moved() == 2)
  }

  @Test("a time a clock set back left far ahead is drawn again")
  func clockSetBack() async throws {
    let times = MailboxMoveTimes.inMemory()
    await migrator(times: times).run()

    advance(-30 * 24 * 60 * 60 * 1_000)
    await migrator(times: times).run()
    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    await migrator(times: times).run()

    #expect(channel.rotations.count == 1)
  }

  @Test("a pass moves one chat, and the next waits for the gap")
  func oneChatPerGap() async throws {
    let migrator = migrator()

    await migrator.run()
    #expect(channel.rotations.count == 1)
    #expect(backupMarks.withLock { $0 } == 1)
    await migrator.run()
    #expect(channel.rotations.count == 1)

    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    await migrator.run()
    #expect(channel.rotations.count == 2)
  }

  @Test(
    "below Maximum the DIDs a join left are made at once, and a try that makes none waits longer")
  func joinLeftoversAreMintedAtOnce() async throws {
    let tries = OSAllocatedUnfairLock(initialState: 0)
    let migrator = migrator(
      on: false, devicesPending: { 1 },
      mintDevices: {
        tries.withLock { $0 += 1 }
        return 0
      })
    func tried(after seconds: Int64) async -> Int {
      advance(seconds * 1_000)
      await migrator.run()
      return tries.withLock { $0 }
    }

    #expect(await tried(after: 0) == 1)
    #expect(await tried(after: 29) == 1)
    #expect(await tried(after: 1) == 2)
    #expect(await tried(after: 59) == 2)
    #expect(await tried(after: 1) == 3)
  }

  @Test("the erase lets go of the wait after a try that made no DID")
  func forgetsTheMintWait() async throws {
    let tries = OSAllocatedUnfairLock(initialState: 0)
    let migrator = migrator(
      on: false, devicesPending: { 1 },
      mintDevices: {
        tries.withLock { $0 += 1 }
        return 0
      })
    await migrator.run()

    await migrator.forgetMintWait()
    await migrator.run()

    #expect(tries.withLock { $0 } == 2)
  }

  @Test("a linked device's DIDs are made one at a time on the same spread as the chat moves")
  func devicesAreMintedOnTheSpread() async throws {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let migrator = migrator(
      devicesPending: { 2 - made.withLock { $0 } }, mintDevice: { made.withLock { $0 += 1 } })

    await migrator.run()
    #expect(made.withLock { $0 } == 0)
    // The least wait is added to the draw, it does not replace a short one
    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds)
    await migrator.run()
    #expect(made.withLock { $0 } == 0)
    advance(30 * 60 * 1_000)
    await migrator.run()
    #expect(made.withLock { $0 } == 1)
    await migrator.run()
    #expect(made.withLock { $0 } == 1)
  }

  @Test(
    "a mailbox that came due while the app did not run waits some minutes, at a session's start or later",
    arguments: [true, false])
  func overdueMintWaits(atStart: Bool) async throws {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let times = MailboxMoveTimes.inMemory(atStart ? ["device_next_new_mint_at": 1] : [:])
    let migrator = migrator(
      devicesPending: { 1 }, mintDevice: { made.withLock { $0 += 1 } }, isMain: false, times: times)
    await migrator.run()
    if !atStart { advance(24 * 60 * 60 * 1_000) }
    if !atStart { await migrator.run() }

    // 5 min and 0.63 of 35 min of open time: a little over 27 min
    await stayOpen(migrator, seconds: 27 * 60)
    #expect(made.withLock { $0 } == 0)
    // Time in which the app did not run is none of it
    advance(24 * 60 * 60 * 1_000)
    await migrator.run()
    #expect(made.withLock { $0 } == 0)
    await stayOpen(migrator, seconds: 60)
    #expect(made.withLock { $0 } == 1)
  }

  @Test("sessions of three minutes add up until the mailbox is made")
  func shortSessionsAddUp() async throws {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let times = MailboxMoveTimes.inMemory(["device_next_new_mint_at": 1])

    var sessions = 0
    while made.withLock({ $0 }) == 0, sessions < 20 {
      sessions += 1
      let session = migrator(
        devicesPending: { 1 }, mintDevice: { made.withLock { $0 += 1 } }, isMain: false,
        times: times)
      await session.run()
      await stayOpen(session, seconds: 3 * 60, until: { made.withLock { $0 } == 1 })
      advance(24 * 60 * 60 * 1_000)
    }

    #expect(sessions == 10)
  }

  @Test("a ready mailbox waits for a quiet link pair however long, with the app off the pair")
  func mintWaitsForAQuietPair() async throws {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let times = MailboxMoveTimes.inMemory(["device_next_new_mint_at": 1])
    let busy = OSAllocatedUnfairLock(initialState: true)
    let clock = clock
    let pair = LinkPairQuiet(
      pairs: { ["did:mb:link"] },
      lastUp: { _ in clock.withLock { $0 } - (busy.withLock { $0 } ? 0 : 41 * 60 * 1_000) },
      hitPending: { _ in false }, times: times, anonymity: FixedAnonymity(isOn: true),
      now: { clock.withLock { $0 } }, draw: { $0.lowerBound })
    let migrator = migrator(
      devicesPending: { 1 }, mintDevice: { made.withLock { $0 += 1 } }, isMain: false,
      times: times, linkPair: pair)
    await migrator.run()

    await stayOpen(migrator, seconds: 60 * 60)
    advance(3 * 24 * 60 * 60 * 1_000)
    await stayOpen(migrator, seconds: 60 * 60)
    #expect(made.withLock { $0 } == 0)
    #expect(await pair.held() == ["did:mb:link"])

    for _ in 0..<3 { await migrator.sessionOpened() }
    #expect(await pair.held().isEmpty)

    busy.withLock { $0 = false }
    await stayOpen(migrator, seconds: 5 * 60, until: { made.withLock { $0 } == 1 })

    #expect(made.withLock { $0 } == 1)
    // And the app leaves the pair alone for a while after it
    #expect(await pair.held() == ["did:mb:link"])
  }

  @Test("a mailbox that was ready before the app opened is not made as it opens")
  func readyMintAtOpen() async throws {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let migrator = migrator(
      devicesPending: { 1 }, mintDevice: { made.withLock { $0 += 1 } }, isMain: false,
      times: .inMemory(["device_new_mint_owed_ms": 1]))
    await migrator.run()

    await stayOpen(migrator, seconds: 150)
    #expect(made.withLock { $0 } == 0)
    await stayOpen(migrator, seconds: 15)
    #expect(made.withLock { $0 } == 1)
  }

  @Test("a wait past the longest is drawn again, not cut down to it")
  func longWaitDrawnAgain() async throws {
    let times = MailboxMoveTimes.inMemory()
    let draws = OSAllocatedUnfairLock(initialState: [0.999_999])
    let migrator = migrator(
      devicesPending: { 1 }, isMain: false, times: times,
      unit: { draws.withLock { $0.popLast() ?? 0.5 } })

    await migrator.run()

    let wait = Duration.seconds(30 * 60) + MailboxMigrator.gap(chatsLeft: 1, unit: 0.5)
    #expect(
      try times.due("device_next_new_mint_at") - clock.withLock { $0 } == wait.wholeMilliseconds)
  }

  @Test("a pair that was up long ago holds no mailbox back")
  func aQuietPairHoldsNothing() async throws {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let times = MailboxMoveTimes.inMemory(["device_next_new_mint_at": 1])
    let migrator = migrator(
      devicesPending: { 1 }, mintDevice: { made.withLock { $0 += 1 } }, isMain: false,
      times: times, linkPair: linkPair(upAgo: 41 * 60 * 1_000, times: times))
    await migrator.run()

    await stayOpen(migrator, seconds: 30 * 60, until: { made.withLock { $0 } == 1 })

    #expect(made.withLock { $0 } == 1)
  }

  @Test("a level lowered ends the wait of a mailbox that is owed, and gives the pair back")
  func loweredLevelEndsTheOwedWait() async throws {
    let times = MailboxMoveTimes.inMemory(
      ["device_new_mint_owed_ms": 600_000, "link_pair_held_sessions": 2])

    await migrator(
      on: false, devicesPending: { 1 }, isMain: false, times: times,
      linkPair: linkPair(upAgo: 0, times: times)
    ).run()

    #expect(try times.due("device_new_mint_owed_ms") == 0)
    #expect(try times.due("link_pair_held_sessions") == 0)
  }

  @Test(
    "the wait drawn for a DID is dropped once none waits or the level fell, and an old one never fires",
    arguments: [(0, true), (1, false)])
  func mintWaitDropped(waiting: Int, on: Bool) async throws {
    let made = OSAllocatedUnfairLock(initialState: 0)
    let mint: @Sendable () async -> Void = { made.withLock { $0 += 1 } }
    // A wait that has passed, as 1.0.2 kept it
    let times = MailboxMoveTimes.inMemory(["device_next_mint_at": 1])

    await migrator(devicesPending: { 1 }, mintDevice: mint, isMain: false, times: times).run()
    #expect(made.withLock { $0 } == 0)
    #expect(try times.due("device_next_new_mint_at") > 0)

    await migrator(on: on, devicesPending: { waiting }, isMain: false, times: times).run()

    #expect(try times.due("device_next_new_mint_at") == 0)
  }

  @Test(
    "below Maximum a run of the main device takes the reports that were kept",
    arguments: [(false, true, 1), (true, true, 0), (false, false, 0)])
  func takesHeldReports(on: Bool, isMain: Bool, expected: Int) async {
    let lists = RecordingRebindLists()

    await migrator(on: on, lists: lists, isMain: isMain).run()

    #expect(lists.taken.withLock { $0 } == expected)
  }

  @Test("a session that opens closes the mailboxes no row names and takes what was kept")
  func cutShortIsSeenToAtStart() async {
    let lists = RecordingRebindLists()
    let closed = OSAllocatedUnfairLock(initialState: 0)
    let migrator = migrator(lists: lists, closeUnnamed: { closed.withLock { $0 += 1 } })

    await migrator.start()

    #expect(await waitUntil { closed.withLock { $0 } == 1 && lists.taken.withLock { $0 } == 1 })
    await migrator.stop()
  }

  @Test("a rebind carries the list for the new root, and the devices follow once the peer answers")
  func rebindCarriesTheList() async throws {
    let lists = RecordingRebindLists()
    let migrator = migrator(lists: lists)

    await migrator.run()
    let rotation = try #require(channel.rotations.first)
    #expect(lists.listed.withLock { $0 } == ["\(rotation.oldDid) \(rotation.mailboxDid)"])
    #expect(lists.moves.withLock { $0 }.isEmpty)

    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    await migrator.run()

    #expect(
      lists.moves.withLock { $0 } == [
        "\(rotation.oldDid) \(rotation.mailboxDid)", "settled \(rotation.mailboxDid)", "sent",
      ])
  }

  @Test("the lists of a move go out once it is stored, not while it holds the writer")
  func listsGoOutAfterTheMove() async throws {
    let tablet = try await LinkedTablet.link(to: storage)
    let migrator = migrator(lists: tablet.lists)
    await migrator.run()
    let rotation = try #require(channel.rotations.first)
    let (chat, peer) =
      rotation.oldDid == Self.ourOne ? ("chat-1", Self.peerOfOne) : ("chat-2", Self.peerOfTwo)
    try await tablet.report(root: rotation.oldDid, peer: peer)
    // Signed with the rebind, so the write of the move has a list to queue
    _ = try await tablet.lists.listFor(old: rotation.oldDid, new: rotation.mailboxDid)
    // Whether each frame of the move left after it was committed: a reader outside the
    // transaction sees nothing of it before that
    let committed = OSAllocatedUnfairLock(initialState: [Bool]())
    let conversations = storage.conversations
    tablet.onSend {
      let record = await Task.detached { try? await conversations.getConversationById(chat) }.value
      let moved = record.map { ConversationMapper.toDomainModel($0) }?.participants
        .contains { $0.isCurrentUser && $0.userId == rotation.mailboxDid }
      committed.withLock { $0.append(moved == true) }
    }

    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    await migrator.run()

    let frames = committed.withLock { $0 }
    #expect(!frames.isEmpty)
    #expect(frames.allSatisfy { $0 })
  }

  @Test(
    "a tablet's DID is taken under the mailbox the chat moved to, made after the move or while it waited",
    arguments: [false, true])
  func reportAroundAMoveOntoAMailbox(whileAwaited: Bool) async throws {
    let tablet = try await LinkedTablet.link(to: storage)
    let migrator = migrator(lists: tablet.lists)
    await migrator.run()
    let rotation = try #require(channel.rotations.first)
    let peer = rotation.oldDid == Self.ourOne ? Self.peerOfOne : Self.peerOfTwo

    if whileAwaited { try await tablet.report(root: rotation.oldDid, peer: peer) }
    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    await migrator.run()
    if !whileAwaited { try await tablet.report(root: rotation.oldDid, peer: peer) }

    #expect(try await tablet.devices(of: rotation.mailboxDid) == [LinkedTablet.did])
    #expect(try await tablet.isSentList(of: rotation.mailboxDid))
    #expect(tablet.owed.last == peer)
    if !whileAwaited { #expect(tablet.released.isEmpty) }
  }

  @Test("the lists an earlier session left are settled once in each session")
  func leftListsAreSettled() async {
    let lists = RecordingRebindLists()
    let migrator = migrator(on: false, lists: lists)
    func settled() -> Int {
      lists.leftSettles.withLock { $0 }
    }

    await migrator.run()
    await migrator.run()
    #expect(settled() == 1)

    await migrator.sessionOpened()
    await migrator.run()
    #expect(settled() == 2)
  }

  @Test("no chat moves while the moves are held")
  func heldMovesNothing() async {
    let held = OSAllocatedUnfairLock(initialState: true)
    let migrator = migrator(movesHeld: { held.withLock { $0 } })

    await migrator.run()
    #expect(channel.rotations.isEmpty)

    held.withLock { $0 = false }
    await migrator.run()
    #expect(channel.rotations.count == 1)
  }

  @Test("a linked device moves no chat")
  func linkedDeviceMovesNothing() async {
    await migrator(isMain: false).run()

    #expect(channel.rotations.isEmpty)
  }

  @Test("with the mode off nothing new is moved")
  func modeOffMovesNothing() async {
    await migrator(on: false).run()
    #expect(channel.rotations.isEmpty)
  }

  @Test("the chat stays on its old DID until the peer's first frame arrives on the new one")
  func chatStaysUntilAnswered() async throws {
    await migrator().run()
    let rotation = try #require(channel.rotations.first)
    // Frames in flight both ways are sealed in the old session and still go to the old DID
    let current = try await ourDid(of: "chat-1")
    #expect(rotation.oldDid == current)

    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    await migrator().run()

    #expect(try await ourDid(of: "chat-1") == rotation.mailboxDid)
    #expect(try await store.get(did: rotation.mailboxDid)?.state == .active)
  }

  @Test("an answer after the level went back moves the chat at once and owes what it dropped")
  func answerAfterTheLevelWentBack() async throws {
    let owed = OSAllocatedUnfairLock(initialState: [String]())
    let record: @Sendable (String, String) async -> Void = { ours, peer in
      owed.withLock { $0.append("\(ours) \(peer)") }
    }
    await migrator(oweResend: record).run()
    let rotation = try #require(channel.rotations.first)
    let chat = rotation.oldDid == Self.ourOne ? "chat-1" : "chat-2"
    // Back to Standard: the move stays out, and what we send still leaves from the old DID, which
    // the contact stops reading once it applies the move
    let standard = migrator(on: false, oweResend: record)
    try await storage.store(
      message("before", in: chat, from: rotation.oldDid, at: 2_000, status: .delivered))
    try await storage.store(
      message("between", in: chat, from: rotation.oldDid, at: 3_000, status: .sent))

    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    await standard.onArrival(ourDid: rotation.mailboxDid, peerDid: rotation.to)

    #expect(try await ourDid(of: chat) == rotation.mailboxDid)
    for id in ["before", "between"] {
      #expect(try await storage.messages.getMessageById(id)?.senderId == rotation.mailboxDid)
    }
    #expect(owed.withLock { $0 } == ["\(rotation.mailboxDid) \(rotation.to)"])
    await standard.onArrival(ourDid: rotation.mailboxDid, peerDid: rotation.to)
    await standard.run()
    #expect(owed.withLock { $0 }.count == 1)
  }

  @Test("the move is on disk: a new migrator goes on where the old one stopped")
  func progressSurvivesARestart() async throws {
    await migrator().run()
    let first = try #require(channel.rotations.first)
    answered.withLock { _ = $0.insert(first.mailboxDid) }
    await migrator().run()

    let progress = try await currentProgress()
    #expect(progress?.moved == 1)
    #expect(progress?.total == 2)

    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    await migrator().run()
    #expect(channel.rotations.count == 2)
    #expect(channel.rotations[1].oldDid != first.oldDid)
  }

  private func currentProgress() async throws -> (
    moved: Int, total: Int, waiting: Int, waitingBack: Int, quiet: Int, quietBack: Int
  )? {
    for try await value in store.observeProgress() { return value }
    return nil
  }

  @Test("a hidden chat is left out of the progress, so it does not show that hidden chats exist")
  func hiddenChatIsNotCounted() async throws {
    try await storage.insert(
      conversationRecord(
        id: "chat-hidden",
        participants: [
          participant("did:peer:2.EzOurHidden", "", isCurrentUser: true),
          participant("did:peer:2.EzPeerHidden", "Hidden", isCurrentUser: false),
        ], isHidden: true))
    #expect(try await currentProgress()?.total == 2)

    let migrator = migrator()
    for _ in 0..<3 {
      await migrator.run()
      advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    }

    #expect(channel.rotations.count == 3)
    let progress = try await currentProgress()
    #expect(progress?.total == 2)
    #expect(progress?.waiting == 2)
  }

  @Test("an unanswered move counts as waiting, and one given up leaves the chat on its DID")
  func givenUpMoveLeavesTheChat() async throws {
    let migrator = migrator()
    await migrator.run()
    let rotation = try #require(channel.rotations.first)
    let chat = rotation.oldDid == Self.ourOne ? "chat-1" : "chat-2"
    #expect(
      await migrator.unanswered(conversationId: chat)
        == ChatMove(oldDid: rotation.oldDid, newDid: rotation.mailboxDid))
    #expect(try await currentProgress()?.waiting == 1)

    await migrator.giveUp(conversationId: chat)

    #expect(await migrator.unanswered(conversationId: chat) == nil)
    #expect(try await currentProgress()?.waiting == 0)
    #expect(try await ourDid(of: chat) == rotation.oldDid)
  }

  @Test("the contact's linked devices hear of a chat's move only once the contact answered")
  func devicesHearOnlyOnceAnswered() async throws {
    // A move given up after a crossing must not leave a device of the contact on a mailbox that is
    // gone. The old DIDs hold sessions with the device.
    let device = "did:peer:2.EzPeerDevice"
    answered.withLock { _ = $0.formUnion([Self.ourOne, Self.ourTwo]) }
    let migrator = migrator(linkedDevices: { _ in [device] })

    await migrator.run()
    let rotation = try #require(channel.rotations.first)
    #expect(!channel.rotations.contains { $0.to == device })

    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    // The other chat moves first, then the telling takes its turn
    for _ in 0..<2 {
      advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
      await migrator.run()
    }

    #expect(channel.rotations.contains { $0.to == device && $0.mailboxDid == rotation.mailboxDid })
  }

  @Test("the copy of a rebind for the contact's linked device carries our list")
  func devicesCopyCarriesTheList() async throws {
    // Without it the contact's device retires every linked device of ours as it follows the move
    let device = "did:peer:2.EzPeerDevice"
    answered.withLock { _ = $0.formUnion([Self.ourOne, Self.ourTwo]) }
    let migrator = migrator(lists: RecordingRebindLists(), linkedDevices: { _ in [device] })

    await migrator.run()
    let rotation = try #require(channel.rotations.first)
    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    // The other chat moves first, and the contact's devices are told a gap after it
    for _ in 0..<2 {
      await migrator.run()
      advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    }
    await migrator.run()

    let copy = try #require(channel.envelopes(to: device).first)
    let body = try JSONObject(parsing: copy).opt("body")
    #expect(DidRebindBody.decode(body)?.devices == Data([1]))
  }

  @Test("at Maximum answers that wait tell the contacts' devices one mailbox per gap")
  func devicesAreToldOnePerGap() async throws {
    let device = "did:peer:2.EzPeerDevice"
    answered.withLock { _ = $0.formUnion([Self.ourOne, Self.ourTwo]) }
    let migrator = migrator(linkedDevices: { _ in [device] })
    for _ in 0..<2 {
      await migrator.run()
      advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    }
    answered.withLock { $0.formUnion(channel.rotations.map(\.mailboxDid)) }
    var told: [Int] = []
    for _ in 0..<3 {
      await migrator.run()
      told.append(channel.rotations.filter { $0.to == device }.count)
      advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    }

    #expect(told == [1, 2, 2])
  }

  @Test("a rebind nobody answered is sent again after 14 days at Maximum, not before")
  func silentRebindIsSentAgain() async throws {
    let migrator = migrator()
    await migrator.run()
    let first = try #require(channel.rotations.first)
    func sentOnFirst() -> Int {
      channel.rotations.filter { $0.mailboxDid == first.mailboxDid }.count
    }
    #expect(sentOnFirst() == 1)

    advance(AppConstants.Mailbox.rotationResendAfter.wholeMilliseconds - Self.day)
    await migrator.run()
    #expect(sentOnFirst() == 1)

    advance(Self.day)
    await migrator.run()
    #expect(sentOnFirst() == 2)
  }

  @Test("at Maximum silent rebinds are sent again one mailbox per gap, not all in one pass")
  func silentRebindsAreSpread() async throws {
    let migrator = migrator()
    await migrator.run()
    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    await migrator.run()
    #expect(channel.rotations.count == 2)

    advance(AppConstants.Mailbox.rotationResendAfter.wholeMilliseconds)
    await migrator.run()
    await migrator.run()
    #expect(channel.rotations.count == 3)

    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    await migrator.run()
    #expect(Set(channel.rotations.suffix(2).map(\.mailboxDid)).count == 2)
  }

  @Test("at Maximum the next move comes before a rebind that is sent again, never both at once")
  func moveComesBeforeResend() async throws {
    let migrator = migrator()
    await migrator.run()
    advance(AppConstants.Mailbox.rotationResendAfter.wholeMilliseconds)

    await migrator.run()

    #expect(channel.rotations.count == 2)
    #expect(Set(channel.rotations.map(\.mailboxDid)).count == 2)

    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    await migrator.run()

    #expect(channel.rotations.count == 3)
    #expect(channel.rotations.last?.mailboxDid == channel.rotations.first?.mailboxDid)
  }

  @Test("a chat nobody answered for 14 days is a quiet one, until the answer comes")
  func silentChatIsQuiet() async throws {
    let migrator = migrator()
    await migrator.run()
    let first = try #require(channel.rotations.first)
    #expect(try await currentProgress()?.quiet == 0)

    advance(AppConstants.Mailbox.rotationResendAfter.wholeMilliseconds)
    // The other chat moves first, then the silent one is asked again
    await migrator.run()
    advance(AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1)
    await migrator.run()
    let silent = try #require(try await currentProgress())
    #expect(silent.quiet == 1 && silent.moved == 0 && silent.total == 2)

    answered.withLock { _ = $0.insert(first.mailboxDid) }
    await migrator.run()
    let moved = try #require(try await currentProgress())
    #expect(moved.quiet == 0 && moved.quietBack == 0 && moved.moved == 1)
  }

  @Test(
    "the answer to a first rebind says whether its chat is a quiet one",
    arguments: [
      (.acked, 0), (.timedOut, 0), (.notConnected, 0),
      (.nacked(code: .gone, retryAfterSeconds: nil), 1),
      (.nacked(code: .paymentRequired, retryAfterSeconds: nil), 1),
      (.nacked(code: .rateLimited, retryAfterSeconds: 5), 0),
    ] as [(AckResult, Int)])
  func refusedChatIsQuiet(answer: AckResult, quiet: Int) async throws {
    channel.rotationAnswer.withLock { $0 = answer }

    await migrator().run()

    #expect(channel.rotations.count == 1)
    #expect(try await currentProgress()?.quiet == quiet)
  }

  @Test("the old DID is closed 2 to 5 days after the answer")
  func oldDidClosedLater() async throws {
    let closed = OSAllocatedUnfairLock(initialState: [String]())
    let forgotten = OSAllocatedUnfairLock(initialState: [String]())
    let failing = OSAllocatedUnfairLock(initialState: true)
    let clock = clock
    let answered = answered
    func make() -> MailboxMigrator {
      MailboxMigrator(
        anonymity: FixedAnonymity(isOn: true), store: store, times: .passed(),
        conversationStore: storage.conversations,
        receiveDids: minting, naviaRepository: navia, channel: channel,
        hasSession: { did, _ in answered.withLock { $0.contains(did) } },
        closeDid: { did in
          closed.withLock { $0.append(did) }
          return failing.withLock { !$0 }
        },
        forgetMarks: { did in forgotten.withLock { $0.append(did) } },
        moveMarks: { _, old, _ in forgotten.withLock { $0.append(old) } },
        linkPair: .none(), firstWrites: .none(storage), groupMemberStore: storage.groupMembers,
        messageStore: storage.messages,
        groupLeaveOutboxStore: GroupLeaveOutboxStore(database: storage.database),
        transaction: GRDBTransactionRunner(database: storage.database),
        settleAdmin: { _ in },
        serviceEndpoint: { "https://mediator.example" }, mediatorDID: "did:peer:2.EzMediator",
        now: { clock.withLock { $0 } }, sleep: { _ in }, unit: { 1 - exp(-1.0) })
    }
    await make().run()
    let rotation = try #require(channel.rotations.first)
    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    await make().run()
    #expect(closed.withLock { $0 }.isEmpty)

    advance(AppConstants.Mailbox.rotationCloseMax.wholeMilliseconds + 1)
    await make().run()
    // The first closing advertise failed: the row stays due and nothing is forgotten yet
    #expect(closed.withLock { $0 } == [rotation.oldDid])
    #expect(try await store.get(did: rotation.mailboxDid)?.oldDid == rotation.oldDid)
    #expect(forgotten.withLock { $0 }.filter { $0 == rotation.oldDid }.count == 1)

    failing.withLock { $0 = false }
    await make().run()
    #expect(closed.withLock { $0 }.count == 2)
    #expect(try await store.get(did: rotation.mailboxDid)?.oldDid == nil)
  }
}

struct FixedAnonymity: MaximumAnonymityRepository {
  let isOn: Bool
  func observe() -> AsyncStream<Bool> { AsyncStream { $0.yield(isOn) } }
}

/// Mints a mailbox DID the way the factory does: a pending row of its own.
final class MintingReceiveDids: ReceiveDidFactory {
  private let store: MailboxStore
  private let count = OSAllocatedUnfairLock(initialState: 0)

  init(store: MailboxStore) { self.store = store }

  func mint(serviceEndpoint: String, routingKeys: [String]) async -> AppResult<String> {
    let number = count.withLock { value -> Int in
      value += 1
      return value
    }
    let did = "did:peer:2.EzMailbox\(number)"
    do {
      try await store.insert(
        MailboxRecord(did: did, wakeKey: Data(repeating: UInt8(number), count: 32)))
      return .success(did)
    } catch {
      return .error(.generalError(message: "no"))
    }
  }
}

/// Records what the migrator asks of the own device lists.
final class RecordingRebindLists: RebindLists {
  let listed = OSAllocatedUnfairLock(initialState: [String]())
  let moves = OSAllocatedUnfairLock(initialState: [String]())
  let taken = OSAllocatedUnfairLock(initialState: 0)
  let leftSettles = OSAllocatedUnfairLock(initialState: 0)

  func listFor(old: String, new: String) async throws -> Data? {
    listed.withLock { $0.append("\(old) \(new)") }
    return Data([1])
  }

  func moved(old: String, new: String) async throws {
    moves.withLock { $0.append("\(old) \(new)") }
  }

  func settle(new: String) async throws {
    moves.withLock { $0.append("settled \(new)") }
  }

  func sendMoved() async throws {
    moves.withLock { $0.append("sent") }
  }

  func settleLeft() async throws {
    leftSettles.withLock { $0 += 1 }
  }

  func dropped(new: String) async throws {}

  func takeHeld() async throws {
    taken.withLock { $0 += 1 }
  }
}
