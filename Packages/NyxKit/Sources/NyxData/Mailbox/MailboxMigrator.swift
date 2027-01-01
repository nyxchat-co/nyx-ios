import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol

/// Where the times of the next move and of the next minting are kept, across starts.
public struct MailboxMoveTimes: Sendable {
  /// The time kept under `key`; 0 when none is.
  public let due: @Sendable (_ key: String) throws -> Int64
  public let keep: @Sendable (_ key: String, _ at: Int64) throws -> Void

  public init(
    due: @escaping @Sendable (String) throws -> Int64,
    keep: @escaping @Sendable (String, Int64) throws -> Void
  ) {
    self.due = due
    self.keep = keep
  }
}

/// Moves the 1:1 chats and the groups of a phone that turned the maximum anonymity mode on onto mailboxes, one
/// chat at a time (`docs/protocols/mailboxes.md`, "Moving a chat").
///
/// A move mints a mailbox `N` for the chat, binds it as the rotation of the chat's DID `O` and
/// sends a `did-rebind` with `N` and a whole PQXDH bundle of it, sealed in the session of `O` and
/// the peer and written on `N`'s own socket, so the main account sends nothing. Until the peer's
/// first frame reaches `N` the chat stays on `O`; then it moves to `N`, and `O` is closed a random
/// 2 to 5 days later. A rebind nobody answered is sent again after 14 days, with a bundle made
/// again. A group moves the same way: its mailbox `N` is the member's new group DID, the rebind goes to
/// every member over each pairwise session from `N`'s socket, and the group moves as soon as the
/// rebinds left (a member who applied one has dropped the session with the old DID, so what still left
/// from it would be unreadable there); from then on the old DID only receives, and a member without a
/// session on `N` is sent the rebind again on a growing backoff. Its old DID is closed 2 to 12 hours
/// later, and not while a member without a session on `N` may still write to it. The gaps between two moves are drawn from an exponential law with the mean
/// `clamp(7 days / chats left, 30 minutes, 6 hours)`, so the moves do not line up with each other.
///
/// Below Maximum the same code moves the chats back, one at a time, from their mailbox `M` to a new
/// DID `D` of the main account, so that push and background ringing return. A move back is the row
/// of `M`: `D` is its `moves_to`, the rebind is packed from `M` and written on `M`'s link, and `D` is
/// advertised on the main socket before it. The rebind of either direction goes in a `Move`, which
/// names the DID the chat leaves, the one it goes to and the link that carries it. The gaps between
/// two moves back average `clamp(1 hour / chats left, 30 seconds, 5 minutes)`. A level that flips
/// while moves are in flight decides what becomes of each by `fate(of:)`.
///
/// Nothing here logs a DID or a conversation.
public actor MailboxMigrator: GroupMoveLeave, ChatMoves {
  struct Chat: Equatable {
    let id: String
    let ourDid: String
    /// The peer of a chat, or every other member of a group.
    let peerDids: [String]
    let isGroup: Bool
  }

  /// One move of a chat or a group, read off its row. A move onto a mailbox is the row of the new
  /// mailbox, which names the DID it replaces; a move back is the row of the mailbox the chat leaves,
  /// which names the DID of the main account it moves to. The rebind is written on the link of
  /// `row.did` in both.
  private struct Move {
    let row: MailboxRecord
    let old: String
    let new: String

    init?(_ row: MailboxRecord) {
      if let old = row.oldDid {
        self.old = old
        new = row.did
      } else if let target = row.movesTo {
        old = row.did
        new = target
      } else {
        return nil
      }
      self.row = row
    }

    var isBack: Bool { row.movesTo != nil }

    /// Whether the contact's first frame on `new` has not come yet.
    var isAwaitingAnswer: Bool {
      isBack ? row.state == .active && row.confirmedAt == 0 : row.state == .pending
    }
  }

  /// What becomes of a move whose rebind has not been answered, given the level now.
  enum Fate: Equatable {
    case send, wait, drop
  }

  /// The refusals that are about this moment and not about the contact.
  private static let notNow: Set<NackCode> = [.rateLimited, .updateRequired, .unavailable]

  private static let tick: Duration = .seconds(15 * 60)
  private static let minimumSleep: Duration = .seconds(15)
  /// The longest wait between two tries to make the DIDs a join left, below Maximum.
  private static let longestMintWait: Duration = .seconds(60 * 60)

  private let anonymity: any MaximumAnonymityRepository
  private let store: MailboxStore
  private let conversationStore: ConversationStore
  private let receiveDids: any ReceiveDidFactory
  private let naviaRepository: any NaviaRepository
  private let channel: any MailboxChannel
  private let hasSession: @Sendable (_ ourDid: String, _ peerDid: String) async -> Bool
  private let closeDid: @Sendable (String) async -> Bool
  private let forgetMarks: @Sendable (String) async -> Void
  private let owesFrames: @Sendable (String) async -> Bool
  private let groupMemberStore: GroupMemberStore
  private let messageStore: MessageStore
  private let groupLeaveOutboxStore: GroupLeaveOutboxStore
  private let transaction: any DatabaseTransactionRunner
  private let rosterLock: AsyncLock
  /// Looks again for a group's admin: a leave may have named the DID we have just moved to.
  private let settleAdmin: @Sendable (_ groupId: String) async -> Void
  /// `via` is the mailbox the marks move onto, or nil for the main socket.
  private let moveMarks: @Sendable (_ peer: String, _ oldOwn: String, _ via: String?) async -> Void
  private let openDid: @Sendable (String) async -> Bool
  private let fundDid: @Sendable (String) async -> Void
  private let closeMailbox: @Sendable (String) async -> Void
  private let removeKeys: @Sendable (String) async -> Void
  private let inCall: @Sendable () async -> Bool
  private let oweResend: @Sendable (_ ourDid: String, _ peerDid: String) async -> Void
  private let linkedDevices: @Sendable (_ peerDid: String) async -> [String]
  private let lists: any RebindLists
  /// Whether no chat is to move yet, either way (`RelinkAtMaximum.holdsMoves`). A move already sent
  /// goes on.
  private let movesHeld: @Sendable () async -> Bool
  /// Whether this session has yet to settle the lists an earlier one left.
  private var listsLeft = true
  private let devicesPending: @Sendable () async -> Int
  private let mintDevice: @Sendable () async -> Void
  private let mintDevices: @Sendable () async -> Int
  /// Closes the mailboxes of a linked device that no row of its DIDs names.
  private let closeUnnamed: @Sendable () async -> Void
  /// When the DIDs a linked device still has to make below Maximum are tried next, and the wait
  /// after a try that made none.
  private var mintRestDue: Int64 = 0
  private var mintRestWait = Duration.zero
  private let isMain: @Sendable () async -> Bool
  private let backupOutdated: @Sendable () -> Void
  private let serviceEndpoint: @Sendable () -> String?
  private let mediatorDID: String
  private let now: @Sendable () -> Int64
  private let sleep: @Sendable (Duration) async throws -> Void
  private let unit: @Sendable () -> Double
  private let log: NyxLog

  /// Held by a move from its mint to its rebind, and by the receiving half while it decides on a
  /// contact's rebind of a chat.
  private let moving = AsyncLock()
  private let times: MailboxMoveTimes
  /// The keys of `times`.
  private enum Due: String {
    case move = "rebind_next_move_at"
    case moveBack = "rebind_next_move_back_at"
    // A wait kept under the earlier key was drawn for chats that no longer get a mailbox
    case mint = "device_next_new_mint_at"
  }
  private var movesBackLeft = 0
  /// The least gap between two mailboxes a linked device makes, which the drawn gap comes on top of.
  static let mintGapMin: Duration = .seconds(30 * 60)
  /// A mailbox that came due while the app did not run, or while the link pair was busy, is not made
  /// at once. The time the app still has to be open for it is drawn once, from `owedWait` seconds,
  /// and kept under `owedKey` in milliseconds, so that short sessions add up to it.
  static let owedKey = "device_new_mint_owed_ms"
  static let owedWait: ClosedRange<Double> = 5 * 60...40 * 60
  /// How long the app is open at a stretch before a mailbox that was ready when the stretch began
  /// is made, drawn from these seconds: not beside what a session dials as it opens.
  static let readyFloor: ClosedRange<Double> = 2 * 60...3 * 60
  /// How often the owed time is counted while the app is open. Two of them with no look: the app did
  /// not run in between.
  private static let owedStep: Duration = .seconds(15)
  private var mintSeen = false
  /// When the owed time was last counted; nil before the first time since the app opened.
  private var owedCounted: Int64?
  /// How long the app has been open at a stretch while a mailbox waited, and the least it has to
  /// be in this stretch, both in milliseconds.
  private var openStretch: Int64 = 0
  private var stretchFloor: Int64 = 0
  private let linkPair: LinkPairQuiet
  private let firstWrites: FirstWriteWait
  private var task: Task<Void, Never>?

  public init(
    anonymity: any MaximumAnonymityRepository, store: MailboxStore, times: MailboxMoveTimes,
    conversationStore: ConversationStore, receiveDids: any ReceiveDidFactory,
    naviaRepository: any NaviaRepository, channel: any MailboxChannel,
    hasSession: @escaping @Sendable (String, String) async -> Bool,
    closeDid: @escaping @Sendable (String) async -> Bool,
    forgetMarks: @escaping @Sendable (String) async -> Void = { _ in },
    owesFrames: @escaping @Sendable (String) async -> Bool = { _ in false },
    moveMarks: @escaping @Sendable (String, String, String?) async -> Void = { _, _, _ in },
    openDid: @escaping @Sendable (String) async -> Bool = { _ in true },
    fundDid: @escaping @Sendable (String) async -> Void = { _ in },
    closeMailbox: @escaping @Sendable (String) async -> Void = { _ in },
    removeKeys: @escaping @Sendable (String) async -> Void = { _ in },
    inCall: @escaping @Sendable () async -> Bool = { false },
    oweResend: @escaping @Sendable (String, String) async -> Void = { _, _ in },
    linkedDevices: @escaping @Sendable (String) async -> [String] = { _ in [] },
    lists: any RebindLists = NoRebindLists(),
    movesHeld: @escaping @Sendable () async -> Bool = { false },
    linkPair: LinkPairQuiet, firstWrites: FirstWriteWait,
    devicesPending: @escaping @Sendable () async -> Int = { 0 },
    mintDevice: @escaping @Sendable () async -> Void = {},
    mintDevices: @escaping @Sendable () async -> Int = { 0 },
    closeUnnamed: @escaping @Sendable () async -> Void = {},
    isMain: @escaping @Sendable () async -> Bool = { true },
    backupOutdated: @escaping @Sendable () -> Void = {},
    groupMemberStore: GroupMemberStore, messageStore: MessageStore,
    groupLeaveOutboxStore: GroupLeaveOutboxStore, transaction: any DatabaseTransactionRunner,
    rosterLock: AsyncLock = AsyncLock(),
    settleAdmin: @escaping @Sendable (String) async -> Void,
    serviceEndpoint: @escaping @Sendable () -> String?, mediatorDID: String,
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    unit: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
    log: NyxLog = NyxLog(.chat)
  ) {
    self.anonymity = anonymity
    self.times = times
    self.store = store
    self.conversationStore = conversationStore
    self.receiveDids = receiveDids
    self.naviaRepository = naviaRepository
    self.channel = channel
    self.hasSession = hasSession
    self.closeDid = closeDid
    self.forgetMarks = forgetMarks
    self.owesFrames = owesFrames
    self.groupMemberStore = groupMemberStore
    self.messageStore = messageStore
    self.groupLeaveOutboxStore = groupLeaveOutboxStore
    self.transaction = transaction
    self.rosterLock = rosterLock
    self.settleAdmin = settleAdmin
    self.moveMarks = moveMarks
    self.openDid = openDid
    self.fundDid = fundDid
    self.closeMailbox = closeMailbox
    self.removeKeys = removeKeys
    self.inCall = inCall
    self.oweResend = oweResend
    self.linkedDevices = linkedDevices
    self.lists = lists
    self.movesHeld = movesHeld
    self.linkPair = linkPair
    self.firstWrites = firstWrites
    self.devicesPending = devicesPending
    self.mintDevice = mintDevice
    self.mintDevices = mintDevices
    self.closeUnnamed = closeUnnamed
    self.isMain = isMain
    self.backupOutdated = backupOutdated
    self.serviceEndpoint = serviceEndpoint
    self.mediatorDID = mediatorDID
    self.now = now
    self.sleep = sleep
    self.unit = unit
    self.log = log
  }

  public func start() {
    guard task == nil else { return }
    // The wait an earlier version kept for a linked device's mailboxes
    if (try? times.due("device_next_mint_at")) ?? 0 != 0 {
      try? times.keep("device_next_mint_at", 0)
    }
    task = Task { [self] in
      await closeUnnamed()
      // What was kept for a chat that has moved since, or for a level since lowered
      await takeHeldReports()
      while !Task.isCancelled {
        await run()
        guard await waitForNext() else { return }
      }
    }
  }

  /// Sleeps until the next pass is due: the tick, or before it the next move back while some remain
  /// and the next mailbox of a linked device (never less than 15 seconds), and ends at once when the
  /// level changes. False when cancelled.
  private func waitForNext() async -> Bool {
    let untilMove = Duration.milliseconds(
      max(((try? times.due(Due.moveBack.rawValue)) ?? 0) - now(), 0))
    let move = movesBackLeft > 0 ? min(Self.tick, max(Self.minimumSleep, untilMove)) : Self.tick
    var due = min(move, untilMint() ?? move)
    if let ends = await firstWrites.release() {
      due = min(due, max(Self.minimumSleep, .milliseconds(ends)))
    }
    let restIn = mintRestDue - now()
    if restIn > 0 { due = min(due, max(Self.minimumSleep, .milliseconds(restIn))) }
    let delay = due
    let level = anonymity.isOn
    let sleeper = sleep
    let anonymity = anonymity
    await withTaskGroup(of: Void.self) { group in
      group.addTask { try? await sleeper(delay) }
      group.addTask {
        for await isOn in anonymity.observe() where isOn != level { return }
        try? await Task.sleep(for: .seconds(24 * 60 * 60))
      }
      await group.next()
      group.cancelAll()
    }
    return !Task.isCancelled
  }

  /// How long until the mailbox of a new chat needs a look; nil when none is scheduled. It is made at
  /// its own time: at the next tick that would be a whole number of them after the session opened.
  private func untilMint() -> Duration? {
    if ((try? times.due(Self.owedKey)) ?? 0) != 0 { return Self.owedStep }
    let at = (try? times.due(Due.mint.rawValue)) ?? 0
    return at == 0 ? nil : max(Self.minimumSleep, .milliseconds(at - now()))
  }

  public func stop() {
    task?.cancel()
    task = nil
  }

  /// A session opened: the times of a linked device's mailbox start a stretch of their own.
  public func sessionOpened() {
    listsLeft = true
    mintSeen = false
    owedCounted = nil
    linkPair.sessionStarted()
  }

  /// One pass: confirms what the peer answered, closes the old DIDs that are due, sends again what
  /// nobody answered, and starts the next move when its time has come: onto a mailbox at Maximum,
  /// back to the main account below it.
  func run() async {
    await firstWrites.release()
    await hastenOldDids()
    await confirmAnswered()
    if listsLeft { await settleLeftLists() }
    await closeDue()
    let silent = await silentRebinds()
    let due = silent + (await unansweredMembers()) + owedDevices
    await mintNextDevice()
    // Only the main device moves chats: a linked device speaks as device DIDs, and a `did-rebind` from it would carry the wrong list and key
    let main = await isMain()
    guard anonymity.isOn else {
      for again in due { await send(again) }
      if main {
        await takeHeldReports()
        await moveNextBack()
      }
      return
    }
    // At Maximum each rebind leaves from a mailbox of its own: one mailbox is written per gap, and
    // the next move comes before a rebind that is sent again
    if main, await moveNext() { return }
    await sendOne(of: due)
  }

  private func takeHeldReports() async {
    do {
      try await lists.takeHeld()
    } catch {
      log.warning("A kept key report was not taken: \(errorTypeName(error))")
    }
  }

  /// Starts the next move when its time has come. False when it started none.
  private func moveNext() async -> Bool {
    forget(.moveBack)
    movesBackLeft = 0
    if await movesHeld() { return false }
    guard let chats = try? await remaining(), let chat = chats.first else { return false }
    let current = now()
    let gap = Self.gap(chatsLeft: chats.count, unit: unit())
    // The next one is kept before this one goes, so a time that cannot be kept moves nothing
    guard isDue(.move, at: current, gap: gap), !(await inCall()), keep(.move, current, gap)
    else { return false }
    await move(chat)
    return true
  }

  /// Whether the time kept under `due` has come. Where none is kept, or one further ahead than any
  /// gap reaches, as after a clock set back, one is drawn `gap` from `current`, so a start alone
  /// moves nothing. False when it cannot be read.
  private func isDue(_ due: Due, at current: Int64, gap: Duration) -> Bool {
    guard let at = try? times.due(due.rawValue) else { return false }
    if at == 0 || at - current > Self.longest(due).wholeMilliseconds {
      _ = keep(due, current, gap)
      return false
    }
    return current >= at
  }

  /// Keeps `due` for `gap` from `current`. False when it could not be kept.
  private func keep(_ due: Due, _ current: Int64, _ gap: Duration) -> Bool {
    do {
      try times.keep(due.rawValue, current + min(gap, Self.longest(due)).wholeMilliseconds)
      return true
    } catch {
      log.warning("The time of a next move was not kept: \(errorTypeName(error))")
      return false
    }
  }

  /// Drops the time kept under `due`: what waits next draws a gap of its own.
  private func forget(_ due: Due) {
    guard let at = try? times.due(due.rawValue), at != 0 else { return }
    try? times.keep(due.rawValue, 0)
  }

  private func moveNextBack() async {
    forget(.move)
    if await movesHeld() {
      movesBackLeft = 0
      return
    }
    guard let chats = try? await remainingBack(), let chat = chats.first else {
      movesBackLeft = 0
      forget(.moveBack)
      return
    }
    movesBackLeft = chats.count
    let current = now()
    let gap = Self.gapBack(chatsLeft: chats.count, unit: unit())
    guard isDue(.moveBack, at: current, gap: gap), !(await inCall()), keep(.moveBack, current, gap)
    else { return }
    await moveBack(chat)
  }

  /// A level that fell leaves a direct chat that has moved onto a mailbox with its old DID open
  /// only until its last frame: the old DID is closed a minute or ten from now at the latest.
  private func hastenOldDids() async {
    guard !anonymity.isOn, let rows = try? await store.confirmedChatRotations() else { return }
    let span = AppConstants.Mailbox.moveBackHastenMax - AppConstants.Mailbox.moveBackHastenMin
    for row in rows {
      let delay =
        AppConstants.Mailbox.moveBackHastenMin.wholeMilliseconds
        + Int64(Double(span.wholeMilliseconds) * unit())
      _ = try? await store.hastenOldClose(did: row.did, at: now() + delay)
    }
  }

  /// Makes the DIDs a linked device still has to make. At Maximum that is the mailbox of one chat
  /// at a time, on the same exponential gaps as the chat moves. Below it the join left them only
  /// when it could not make them all, or the mediator refused more that day: they are made at once,
  /// and a try that got nowhere waits longer each time.
  private func mintNextDevice() async {
    guard anonymity.isOn else {
      forgetOwedMint()
      return await mintRest()
    }
    let waiting = await devicesPending()
    // The wait drawn for a queue that emptied never fires on the next new chat
    guard waiting > 0 else { return forgetOwedMint() }
    let current = now()
    let first = !mintSeen
    mintSeen = true
    guard let owed = try? times.due(Self.owedKey) else { return }
    if owed != 0 {
      guard countedDown(owed, at: current) else { return }
      if await linkPair.busy() { return linkPair.mintWaits() }
      guard keepOwed(0) else { return }
      return await mint()
    }
    if let at = try? times.due(Due.mint.rawValue), at != 0, current >= at,
      first || current - at > 2 * Self.owedStep.wholeMilliseconds
    {
      return owe(at: current)
    }
    var gap = Self.mintGapMin + Self.gap(chatsLeft: waiting, unit: unit())
    // A wait past the longest is drawn again: cut down to it, it would be one time of day later
    for _ in 0..<8 where gap > Self.longest(.mint) {
      gap = Self.mintGapMin + Self.gap(chatsLeft: waiting, unit: unit())
    }
    guard isDue(.mint, at: current, gap: gap) else { return }
    if await linkPair.busy() {
      // Ready: it waits for the pair alone from here on
      guard keepOwed(1) else { return }
      forget(.mint)
      owedCounted = current
      return linkPair.mintWaits()
    }
    guard keep(.mint, current, gap) else { return }
    await mint()
  }

  private func forgetOwedMint() {
    forget(.mint)
    forget(Self.owedKey)
    owedCounted = nil
    linkPair.release()
  }

  /// Draws the open-app time a mailbox that is due still waits, in place of its time of day.
  private func owe(at current: Int64) {
    let range = Self.owedWait
    let wait = range.lowerBound + unit() * (range.upperBound - range.lowerBound)
    guard keepOwed(Int64(wait * 1_000)) else { return }
    forget(.mint)
    owedCounted = current
  }

  /// Takes the time the app was open off what is owed; true once it is used up.
  private func countedDown(_ owed: Int64, at current: Int64) -> Bool {
    var left = min(owed, Int64(Self.owedWait.upperBound) * 1_000)
    let lived = owedCounted.map { current - $0 }
    if let lived, (0...2 * Self.owedStep.wholeMilliseconds).contains(lived) {
      left -= lived
      openStretch += lived
    } else {
      openStretch = 0
      let range = Self.readyFloor
      let floor = range.lowerBound + unit() * (range.upperBound - range.lowerBound)
      stretchFloor = owed <= 1 ? Int64(floor * 1_000) : 0
    }
    owedCounted = current
    // Used up is kept as the least there is: 0 is nothing owed
    return keepOwed(max(left, 1)) && left <= 0 && openStretch >= stretchFloor
  }

  private func mint() async {
    linkPair.release()
    linkPair.hold()
    await mintDevice()
  }

  private func forget(_ key: String) {
    guard let kept = try? times.due(key), kept != 0 else { return }
    try? times.keep(key, 0)
  }

  private func keepOwed(_ milliseconds: Int64) -> Bool {
    do {
      try times.keep(Self.owedKey, milliseconds)
      return true
    } catch {
      log.warning("The wait for a mailbox was not kept: \(errorTypeName(error))")
      return false
    }
  }

  /// The erase of the phone: a wait after the erased account's tries does not hold the next one's.
  public func forgetMintWait() {
    mintRestDue = 0
    mintRestWait = .zero
  }

  private func mintRest() async {
    guard now() >= mintRestDue, await devicesPending() > 0 else { return }
    mintRestWait =
      await mintDevices() > 0
      ? Self.minimumSleep
      : min(max(mintRestWait, Self.minimumSleep) * 2, Self.longestMintWait)
    mintRestDue = await devicesPending() > 0 ? now() + mintRestWait.wholeMilliseconds : 0
  }

  /// The wait before the next move with `chatsLeft` chats still to move: exponential, mean
  /// `clamp(7 days / chatsLeft, 30 minutes, 6 hours)`.
  static func gap(chatsLeft: Int, unit: Double) -> Duration {
    let window = AppConstants.Mailbox.rotationWindow
    let mean = min(
      max(window / max(chatsLeft, 1), AppConstants.Mailbox.rotationGapMin),
      AppConstants.Mailbox.rotationGapMax)
    let draw = -Foundation.log(max(1 - unit, Double.leastNonzeroMagnitude))
    return .milliseconds(Int64(Double(mean.wholeMilliseconds) * draw))
  }

  /// The wait before the next move back with `chatsLeft` chats still on a mailbox: exponential,
  /// mean `clamp(1 hour / chatsLeft, 30 seconds, 5 minutes)`, and never under 30 seconds.
  static func gapBack(chatsLeft: Int, unit: Double) -> Duration {
    let window = AppConstants.Mailbox.moveBackWindow
    let mean = min(
      max(window / max(chatsLeft, 1), AppConstants.Mailbox.moveBackGapMin),
      AppConstants.Mailbox.moveBackGapMax)
    let draw = -Foundation.log(max(1 - unit, Double.leastNonzeroMagnitude))
    return max(
      .milliseconds(Int64(Double(mean.wholeMilliseconds) * draw)),
      AppConstants.Mailbox.moveBackGapMin)
  }

  /// No gap is drawn longer than these, four times the longest mean (nyx-android's
  /// `LONGEST_GAP_MS`): a kept time further ahead was not drawn by this clock.
  static let longestGap = AppConstants.Mailbox.rotationGapMax * 4
  static let longestGapBack = AppConstants.Mailbox.moveBackGapMax * 4

  private static func longest(_ due: Due) -> Duration {
    due == .moveBack ? longestGapBack : longestGap
  }

  /// What becomes of a move whose peer has not answered: a rebind not yet sent is sent in its own
  /// direction and undone in the other; a sent one is sent again after 14 days in its own direction,
  /// and in the other left alone until the mediator no longer holds it, then undone.
  static func fate(isBack: Bool, atMaximum: Bool, sentAt: Int64, now: Int64) -> Fate {
    let silent = now - sentAt
    if isBack == atMaximum {
      guard sentAt > 0 else { return .drop }
      return silent >= AppConstants.Mailbox.moveBackAbandonAfter.wholeMilliseconds ? .drop : .wait
    }
    guard sentAt > 0 else { return .send }
    // A rebind dated far ahead was sent before the clock was set back
    return silent >= AppConstants.Mailbox.rotationResendAfter.wholeMilliseconds
      || -silent > longestGap.wholeMilliseconds ? .send : .wait
  }

  private func remaining() async throws -> [Chat] {
    let direct: [Chat] = try await store.unmovedDirectChats().compactMap { record in
      let conversation = ConversationMapper.toDomainModel(record)
      guard let own = conversation.participants.first(where: \.isCurrentUser),
        let peer = conversation.participants.first(where: { !$0.isCurrentUser })
      else { return nil }
      return Chat(id: conversation.id, ourDid: own.userId, peerDids: [peer.userId], isGroup: false)
    }
    var groups: [Chat] = []
    for record in try await store.unmovedGroups() {
      guard let own = try await groupMemberStore.getOurGroupDid(groupId: record.id) else {
        continue
      }
      groups.append(
        Chat(
          id: record.id, ourDid: own,
          peerDids: try await groupMemberStore.getOtherMemberDids(groupId: record.id),
          isGroup: true))
    }
    // The next move is drawn from chats and groups together, so a group is no more likely to come last
    return shuffled(direct + groups)
  }

  /// The chats and groups that run on a mailbox with no move under way: the ones to move back.
  private func remainingBack() async throws -> [Chat] {
    var all: [Chat] = []
    for (mailboxDid, record) in try await store.movableBack() {
      if record.type == ConversationType.group.rawValue {
        guard try await groupMemberStore.getOurGroupDid(groupId: record.id) == mailboxDid else {
          continue
        }
        all.append(
          Chat(
            id: record.id, ourDid: mailboxDid,
            peerDids: try await groupMemberStore.getOtherMemberDids(groupId: record.id),
            isGroup: true))
        continue
      }
      let conversation = ConversationMapper.toDomainModel(record)
      guard let own = conversation.participants.first(where: \.isCurrentUser),
        own.userId == mailboxDid,
        let peer = conversation.participants.first(where: { !$0.isCurrentUser })
      else { continue }
      all.append(
        Chat(id: conversation.id, ourDid: mailboxDid, peerDids: [peer.userId], isGroup: false))
    }
    return shuffled(all)
  }

  private func shuffled(_ chats: [Chat]) -> [Chat] {
    var all = chats
    for index in stride(from: all.count - 1, to: 0, by: -1) {
      all.swapAt(index, min(Int(unit() * Double(index + 1)), index))
    }
    return all
  }

  private func move(_ chat: Chat) async {
    guard let endpoint = serviceEndpoint() else { return }
    // Held while the receiving half decides on a contact's rebind, so a crossing is never half seen
    try? await moving.withLock {
      guard
        case .success(let mailboxDid) = await receiveDids.mint(
          serviceEndpoint: endpoint, routingKeys: [mediatorDID])
      else { return }
      do {
        // Read again: the contact's own move may have been applied since the chat was picked
        var peerDids = chat.peerDids
        if !chat.isGroup {
          guard let peer = try await self.chat(chat.id)?.peerDid else { return }
          peerDids = [peer]
        }
        try await store.bindRotation(did: mailboxDid, conversation: chat.id, oldDid: chat.ourDid)
        guard let row = try await store.get(did: mailboxDid), let move = Move(row) else { return }
        let acked = try await sendRebind(move, peerDids: peerDids, devicesToo: chat.isGroup)
        if acked == 0 && !peerDids.isEmpty {
          log.warning("A chat could not be moved yet: no rebind was taken")
        }
      } catch is CancellationError {
        return
      } catch {
        log.warning("A chat could not be moved yet: \(errorTypeName(error))")
      }
    }
  }

  /// Makes the DID of the main account a chat moves back to, records the move on the chat's
  /// mailbox before anything leaves, and sends the rebind from the mailbox on its own link. A
  /// rebind the mediator took nowhere undoes the move: the chat stays on its mailbox and is
  /// picked again later.
  private func moveBack(_ chat: Chat) async {
    guard let endpoint = serviceEndpoint() else { return }
    try? await moving.withLock {
      // The link of the mailbox comes up before anything is made: a link that does not come up
      // would otherwise cost a new DID and a fund on every try
      guard !(await inCall()), await channel.bringUp(chat.ourDid, timeout: .seconds(20)),
        case .success(let mainDid) = await naviaRepository.generateDID(
          serviceEndpoint: endpoint, routingKeys: [mediatorDID])
      else { return }
      do {
        var peerDids = chat.peerDids
        if !chat.isGroup {
          guard let peer = try await self.chat(chat.id)?.peerDid else { return }
          peerDids = [peer]
        }
        guard try await store.bindMoveBack(did: chat.ourDid, newDid: mainDid) == 1,
          let row = try await store.get(did: chat.ourDid), let move = Move(row)
        else {
          await removeKeys(mainDid)
          return
        }
        let acked = try await sendRebind(move, peerDids: peerDids, devicesToo: chat.isGroup)
        // A rebind that may have reached the mediator is not undone: the contact could apply it
        let left = try await store.get(did: move.row.did)?.rebindSentAt ?? 0
        if acked == 0 && !peerDids.isEmpty && left == 0 {
          await dropBack(move)
          log.warning("A chat could not be moved back yet: no rebind was taken")
        }
      } catch is CancellationError {
        return
      } catch {
        log.warning("A chat could not be moved back yet: \(errorTypeName(error))")
      }
    }
  }

  /// Undoes a move back: the mailbox is the chat's again, and the DID it was to move to is closed
  /// and forgotten.
  private func dropBack(_ move: Move) async {
    // A move the contact already answered is not undone
    guard (try? await store.abandonMoveBack(did: move.row.did)) == 1 else { return }
    // The closing advertise reads the chat, which no longer names the new DID, as closing it
    _ = await closeDid(move.new)
    try? await lists.dropped(new: move.new)
    await removeKeys(move.new)
    await forgetMarks(move.new)
  }

  /// Sends the rebind to each of `peerDids`, a bundle of its own for each, all on the link of the
  /// row's mailbox, and records it as sent once one full attempt got at least one of them taken: a
  /// member whose rebind was not taken does not stop the ones after them, and does not hold the
  /// move (they are tried again, `unansweredMembers`). A rebind a member already applied is ignored
  /// when it comes again. A group member's linked devices are told at once when `devicesToo`; a
  /// chat's are told once the contact answered (`confirmAnswered`), at Maximum on a resend turn,
  /// since a move given up after a
  /// crossing would leave a device on a DID that is gone. The new DID of a move back is advertised
  /// on the main socket first, each time, and nothing leaves while that fails; it is funded once a
  /// rebind was taken, and again when the contact answers.
  ///
  /// A chat whose rebind the mediator refused, or that is asked again because nobody answered, is
  /// noted as a quiet one: it is tried on and on, but it leaves the strip above the chat list
  /// (`MailboxMigrationProgress.inStrip`).
  ///
  /// - Returns: how many members the mediator took the rebind for.
  @discardableResult
  private func sendRebind(
    _ move: Move, peerDids: [String], devicesToo: Bool, record: Bool = true
  ) async throws -> Int {
    var acked = 0
    var unsure = false
    var refused = false
    if move.isBack && move.row.confirmedAt == 0 {
      guard await openDid(move.new) else { return 0 }
    }
    // Signed once and kept, so every repeat of the rebind carries the same bytes
    let devices = try await lists.listFor(old: move.old, new: move.new)
    for peerDid in peerDids {
      try Task.checkCancellation()
      guard case .success(let bundle) = await naviaRepository.mintRatchetBundle(did: move.new)
      else { continue }
      let envelope = ControlEnvelope.frame(
        .didRebind, body: DidRebindBody.encoded(did: move.new, bundle: bundle, devices: devices),
        from: move.old, to: peerDid)
      do {
        let result = try await channel.sendRotation(
          mailboxDid: move.row.did, from: move.old, to: peerDid, envelope: envelope)
        if case .acked = result {
          acked += 1
          if move.isBack { await fundDid(move.new) }
          if devicesToo { try await rebindLinkedDevices(of: peerDid, move) }
        } else if result == .timedOut {
          unsure = true
        } else if case .failed = result {
          unsure = true
        } else if case .nacked(let code, _) = result, !Self.notNow.contains(code) {
          refused = true
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        continue
      }
    }
    if record, acked > 0 || unsure || peerDids.isEmpty {
      try await store.recordRebindSent(did: move.row.did, at: now())
      backupOutdated()
    }
    let again = move.row.rebindSentAt > 0
    if !devicesToo, let conversation = move.row.conversation,
      again || refused || acked > 0 || unsure
    {
      try await store.setQuietMove(conversation: conversation, again || refused)
    }
    return acked
  }

  /// Tells each linked device of `peerDid` that holds a session with the old DID as well, a bundle
  /// of its own for each (navia's `docs/protocol.md`, 2.7). A device with no session is not asked
  /// for one: that `init` would travel alone.
  private func rebindLinkedDevices(of peerDid: String, _ move: Move) async throws {
    let devices = await linkedDevices(peerDid)
    if devices.isEmpty { return }
    // The copy names our list as the contact's own does: their device retires every linked device
    // of ours that a rebind does not name
    let ownList = try await lists.listFor(old: move.old, new: move.new)
    for device in devices {
      try Task.checkCancellation()
      guard await hasSession(move.old, device),
        case .success(let bundle) = await naviaRepository.mintRatchetBundle(did: move.new)
      else { continue }
      let envelope = ControlEnvelope.frame(
        .didRebind,
        body: DidRebindBody.encoded(did: move.new, bundle: bundle, devices: ownList),
        from: move.old, to: device)
      _ = try? await channel.sendRotation(
        mailboxDid: move.row.did, from: move.old, to: device, envelope: envelope)
    }
  }

  private func confirmAnswered() async {
    let rows =
      ((try? await store.pendingRotations()) ?? []) + ((try? await store.pendingMovesBack()) ?? [])
    for row in rows where row.rebindSentAt > 0 {
      if let conversationId = row.conversation,
        let group = try? await groupConversation(conversationId)
      {
        await confirmGroup(row, group)
        continue
      }
      // Several answers may be waiting, and each telling writes on a mailbox of its own
      await confirmChat(rowDid: row.did, devicesNow: !anonymity.isOn)
    }
  }

  /// Moves a chat onto its new DID once the contact has a session there. The contact dropped its
  /// session with the old DID when it applied the rebind, so what we sent from the old DID since
  /// then never opened: it is owed again over the new session. What we sent before moves to the
  /// new DID with the chat, so it stays ours. Runs under the lock of the moves, so a crossed rebind
  /// is never applied halfway through it.
  private func confirmChat(rowDid: String, devicesNow: Bool) async {
    do {
      try await moving.withLock {
        guard let row = try await store.get(did: rowDid), row.rebindSentAt > 0,
          let move = Move(row), move.isAwaitingAnswer,
          let conversationId = row.conversation,
          let chat = try await self.chat(conversationId), chat.conversation.type == .direct,
          await hasSession(move.new, chat.peerDid)
        else { return }
        let span = AppConstants.Mailbox.rotationCloseMax - AppConstants.Mailbox.rotationCloseMin
        let delay =
          AppConstants.Mailbox.rotationCloseMin.wholeMilliseconds
          + Int64(Double(span.wholeMilliseconds) * unit())
        try await transaction {
          try await messageStore.rebindSender(
            conversationId: conversationId, from: move.old, to: move.new)
          try await conversationStore.updateParticipants(
            conversationId: conversationId, participants: chat.participants(movedTo: move.new))
          try await confirm(move, closeOldAt: now() + delay)
          try await store.setQuietMove(conversation: conversationId, false)
          try await lists.moved(old: move.old, new: move.new)
          // The marks on the peer renew on the new link from now on: on the mailbox's, or on the
          // main socket after a move back
          await moveMarks(chat.peerDid, move.old, move.isBack ? nil : move.new)
          await oweResend(move.new, chat.peerDid)
        }
        await settleLists(move.new)
        await sendMovedLists()
        // The move can no longer be given up, so the contact's linked devices follow it now, while
        // the old DID still has its sessions
        if devicesNow {
          try await rebindLinkedDevices(of: chat.peerDid, move)
        } else {
          owedDevices.append(.devices(chat.peerDid, move))
        }
        if move.isBack {
          await fundDid(move.new)
          log.info("A chat moved back to the main account")
        }
      }
    } catch {
      log.warning("A moved chat was not recorded yet: \(errorTypeName(error))")
    }
  }

  private func settleLeftLists() async {
    do {
      try await moving.withLock { try await lists.settleLeft() }
      listsLeft = false
    } catch {
      log.warning("The lists of moved roots were not read: \(errorTypeName(error))")
    }
  }

  /// Outside the transaction of the move: a list is signed by the keys, not by the database.
  private func settleLists(_ new: String) async {
    do {
      try await lists.settle(new: new)
    } catch {
      log.warning("The list of a moved root was not signed: \(errorTypeName(error))")
    }
  }

  /// Outside the transaction of the move, which holds the writer: this one waits for the network.
  private func sendMovedLists() async {
    do {
      try await lists.sendMoved()
    } catch {
      log.warning("The lists of a moved chat were not sent: \(errorTypeName(error))")
    }
  }

  private func confirm(_ move: Move, closeOldAt: Int64) async throws {
    if move.isBack {
      // A move undone meanwhile rolls the whole confirmation back
      guard
        try await store.confirmMoveBack(
          did: move.row.did, closeOldAt: closeOldAt, confirmedAt: now()) == 1
      else { throw CancellationError() }
    } else {
      try await store.confirmRotation(did: move.row.did, closeOldAt: closeOldAt, confirmedAt: now())
    }
  }

  private func closeDue() async {
    if let due = try? await store.closingDue(now: now()) {
      for rotation in due {
        guard let old = rotation.oldDid else { continue }
        // The row is cleared only once the mediator took the closing advertise; a refusal leaves it
        // due, and the next pass tries again
        guard !(await owesFrames(old)) else { continue }
        if await heldForMembers(Move(rotation)) { continue }
        guard await closeDid(old) else {
          log.warning("The old DID of a moved chat was not closed yet")
          continue
        }
        await forgetMarks(old)
        _ = try? await store.finishRotation(did: rotation.did)
      }
    }
    await closeLeftMailboxes()
  }

  /// A mailbox whose chat moved back is handed to the closer once nothing is owed from it: it
  /// closes here at once, which also ends the move in the same statement, and its `mailbox-close`
  /// follows, paced.
  private func closeLeftMailboxes() async {
    guard let due = try? await store.backClosingDue(now: now()) else { return }
    for row in due {
      guard !(await owesFrames(row.did)), !(await heldForMembers(Move(row))) else { continue }
      await closeMailbox(row.did)
    }
  }

  /// A rebind that is due to be sent again, all of it from one mailbox.
  private enum Again {
    /// Nobody answered the move.
    case silent(Move, conversationId: String)
    /// Members of a moved group have no session on its new DID.
    case members([String], rotationDid: String, Move)
    /// The linked devices of a contact who answered a move.
    case devices(String, Move)
  }

  /// The tellings of contacts' devices that wait for their turn. Kept by this process only: a
  /// device that is not told learns the new DID from its contact's main device.
  private var owedDevices: [Again] = []

  /// The moves whose peer has not answered and is due the rebind again, as `fate(of:)` says; those
  /// it says to drop are undone here.
  private func silentRebinds() async -> [Again] {
    let rows =
      ((try? await store.pendingRotations()) ?? []) + ((try? await store.pendingMovesBack()) ?? [])
    var due: [Again] = []
    for row in rows {
      guard let move = Move(row), let conversationId = row.conversation else { continue }
      switch Self.fate(
        isBack: move.isBack, atMaximum: anonymity.isOn, sentAt: row.rebindSentAt, now: now())
      {
      case .wait: continue
      case .drop: await undo(move, conversationId: conversationId)
      case .send: due.append(.silent(move, conversationId: conversationId))
      }
    }
    return due
  }

  /// Sends one of `due`, picked at random, when a gap has passed since a mailbox was last written
  /// here.
  private func sendOne(of due: [Again]) async {
    guard !due.isEmpty else { return }
    let current = now()
    let gap = Self.gap(chatsLeft: due.count, unit: unit())
    guard isDue(.move, at: current, gap: gap), keep(.move, current, gap) else { return }
    await send(due[min(due.count - 1, Int(unit() * Double(due.count)))])
  }

  private func send(_ again: Again) async {
    switch again {
    case .devices(let peerDid, let move):
      owedDevices.removeAll {
        if case .devices(peerDid, let owed) = $0 { owed.row.did == move.row.did } else { false }
      }
      try? await moving.withLock { try await rebindLinkedDevices(of: peerDid, move) }
    case .silent(let move, let conversationId):
      await resend(move, conversationId: conversationId)
    case .members(let members, let rotationDid, let move):
      let hour: Int64 = 3_600_000
      for member in members {
        let key = rotationDid + member
        let failures = (retries[key]?.failures ?? 0) + 1
        retries[key] = Retry(
          failures: failures, nextAt: now() + min(hour << min(failures, 5), 24 * hour))
        _ = try? await sendRebind(move, peerDids: [member], devicesToo: true, record: false)
      }
    }
  }

  private func resend(_ move: Move, conversationId: String) async {
    let peerDids: [String]
    let isGroup: Bool
    if let group = try? await groupConversation(conversationId) {
      guard await groupIsOurs(group, move) else {
        await undo(move, conversationId: conversationId)
        return
      }
      peerDids = (try? await groupMemberStore.getOtherMemberDids(groupId: group.id)) ?? []
      isGroup = true
    } else if let chat = try? await chat(conversationId) {
      peerDids = [chat.peerDid]
      isGroup = false
    } else {
      return
    }
    do {
      // A move back is sent under the lock of the moves, so one that is still being made is not
      // sent twice
      try await moving.withLock {
        try await sendRebind(move, peerDids: peerDids, devicesToo: isGroup)
      }
    } catch {
      log.warning("A rebind was not sent again yet: \(errorTypeName(error))")
    }
  }

  /// Lets a move that cannot or need not happen any more go: a move back is undone, a group's
  /// mailbox is let go once no leave or removal is queued from it, and a chat's stays on its DID
  /// and moves again later.
  private func undo(_ move: Move, conversationId: String) async {
    if move.isBack {
      // Under the lock of the moves, so a move back still being made is not undone halfway
      try? await moving.withLock { await dropBack(move) }
    } else if (try? await groupConversation(conversationId)) != nil {
      await releaseUnlessOwed(move.row)
    } else {
      _ = try? await store.releaseRotation(did: move.row.did)
      try? await lists.dropped(new: move.row.did)
    }
  }

  /// Lets the mailbox of a move that cannot happen any more go, once no leave or removal is queued
  /// from it: one that is goes out from the mailbox first, and the sweep closes it after.
  private func releaseUnlessOwed(_ rotation: MailboxRecord) async {
    if await owesFrames(rotation.did) {
      try? await groupLeaveOutboxStore.dropQueued(
        ourGroupDid: rotation.did,
        before: now() - AppConstants.Mailbox.groupRotationHold.wholeMilliseconds)
      return
    }
    _ = try? await store.releaseRotation(did: rotation.did)
    try? await lists.dropped(new: rotation.did)
  }

  private struct Retry {
    let failures: Int
    let nextAt: Int64
  }

  private var retries: [String: Retry] = [:]
  private var owedResend: Set<String> = []

  /// After the move, members who have no session on the new DID get the rebind again, each on a
  /// backoff that doubles up to a day, and those whose session appeared are owed what we sent them
  /// from the old DID in between, once. A member who is only offline picks up the first rebind from
  /// the mediator and ignores the later ones.
  private func unansweredMembers() async -> [Again] {
    let rows =
      ((try? await store.confirmedGroupRotations()) ?? [])
      + ((try? await store.confirmedGroupMovesBack()) ?? [])
    let hour: Int64 = 3_600_000
    var due: [Again] = []
    for rotation in rows {
      guard let move = Move(rotation), let conversationId = rotation.conversation,
        let group = try? await groupConversation(conversationId),
        let members = try? await groupMemberStore.getOtherMemberDids(groupId: group.id)
      else { continue }
      // The members of one move share its mailbox, so they are sent the rebind together
      var waiting: [String] = []
      for member in members {
        let key = rotation.did + member
        if await hasSession(move.new, member) {
          retries[key] = nil
          if owedResend.insert(key).inserted { await oweResend(move.new, member) }
          continue
        }
        let current = now()
        guard
          current - rotation.closeOldAt < AppConstants.Mailbox.groupRotationHold.wholeMilliseconds
        else {
          // Nobody's session came in the hold: what is queued from the new DID is let go
          try? await groupLeaveOutboxStore.dropQueued(
            ourGroupDid: move.new,
            before: current - AppConstants.Mailbox.groupRotationHold.wholeMilliseconds)
          continue
        }
        guard current >= retries[key]?.nextAt ?? rotation.rebindSentAt + hour else { continue }
        waiting.append(member)
      }
      if !waiting.isEmpty { due.append(.members(waiting, rotationDid: rotation.did, move)) }
    }
    return due
  }

  /// Whether the old DID of a moved group stays open: a member without a session with the new DID
  /// may still write to it, for up to 30 days after the move (the due time is at most 12 hours
  /// after it, so the bound is the due time plus the hold).
  private func heldForMembers(_ move: Move?) async -> Bool {
    guard let move, let conversationId = move.row.conversation,
      let group = try? await groupConversation(conversationId),
      (try? await groupMemberStore.getOurGroupDid(groupId: group.id)) != nil,
      now() < move.row.closeOldAt + AppConstants.Mailbox.groupRotationHold.wholeMilliseconds,
      let members = try? await groupMemberStore.getOtherMemberDids(groupId: group.id)
    else { return false }
    for member in members {
      if !(await hasSession(move.new, member)) { return true }
    }
    return false
  }

  private var reissued: [String: Int64] = [:]

  /// A frame of `peerDid` arrived on `ourDid`. On the new DID of a chat's move it is the contact's
  /// answer, and the chat moves at once: every frame sent from the old DID until then is dropped by
  /// the contact. On the old DID of a group that moved, the member who still writes there has not
  /// applied the rebind, so they get it again, minutes later so that a frame that reaches the old
  /// DID does not show on the new one at once, once per arrival and not more than once a day.
  public func onArrival(ourDid: String, peerDid: String) async {
    // The move's own protocol, which spreads what it writes itself: not held to the mailbox the
    // frame came on
    await MailboxReach.$current.withValue(nil) { await arrived(ourDid: ourDid, peerDid: peerDid) }
  }

  private func arrived(ourDid: String, peerDid: String) async {
    if let row = try? await store.get(did: ourDid), row.state == .pending, row.oldDid != nil {
      await confirmChat(rowDid: ourDid, devicesNow: true)
      return
    }
    if let row = try? await store.moveBack(newDid: ourDid), row.confirmedAt == 0 {
      await confirmChat(rowDid: row.did, devicesNow: true)
      return
    }
    let confirmed: MailboxRecord?
    if let forward = try? await store.confirmedRotation(oldDid: ourDid) {
      confirmed = forward
    } else {
      confirmed = try? await store.confirmedMoveBack(mailboxDid: ourDid)
    }
    guard let row = confirmed, let move = Move(row), let conversationId = row.conversation,
      let group = try? await groupConversation(conversationId),
      let members = try? await groupMemberStore.getOtherMemberDids(groupId: group.id),
      members.contains(peerDid), !(await hasSession(move.new, peerDid)),
      now() < row.closeOldAt + AppConstants.Mailbox.groupRotationHold.wholeMilliseconds
    else { return }
    let key = ourDid + peerDid
    if let last = reissued[key], now() - last < 86_400_000 { return }
    reissued[key] = now()
    let span = AppConstants.Mailbox.groupReissueMax - AppConstants.Mailbox.groupReissueMin
    let wait =
      AppConstants.Mailbox.groupReissueMin
      + .milliseconds(Int64(Double(span.wholeMilliseconds) * unit()))
    try? await sleep(wait)
    _ = try? await sendRebind(move, peerDids: [peerDid], devicesToo: true, record: false)
  }

  public nonisolated func holdingMoves(_ body: @Sendable () async throws -> Void) async throws {
    try await moving.withLock { try await body() }
  }

  public func unanswered(conversationId: String) async -> ChatMove? {
    guard let move = await ownMove(conversationId: conversationId), move.isAwaitingAnswer,
      move.row.rebindSentAt > 0
    else { return nil }
    return ChatMove(oldDid: move.old, newDid: move.new)
  }

  public func giveUp(conversationId: String) async {
    guard let move = await ownMove(conversationId: conversationId), move.isAwaitingAnswer,
      move.row.rebindSentAt > 0
    else { return }
    if move.isBack {
      await dropBack(move)
    } else {
      _ = try? await store.releaseRotation(did: move.row.did)
      try? await lists.dropped(new: move.row.did)
    }
    log.info("A chat move crossed the contact's and was given up")
  }

  /// Our move of `conversationId` that has not finished, onto a mailbox or back.
  private func ownMove(conversationId: String) async -> Move? {
    if let row = try? await store.rotation(conversation: conversationId) { return Move(row) }
    guard let row = try? await store.moveBack(conversation: conversationId) else { return nil }
    return Move(row)
  }

  public func ownMoveEnds(groupId: String) async -> [String] {
    guard let move = await ownMove(conversationId: groupId) else { return [] }
    return [move.old, move.new]
  }

  public func beforeLeave(groupId: String) async {
    guard let move = await ownMove(conversationId: groupId) else { return }
    _ = await channel.bringUp(move.row.did, timeout: .seconds(20))
  }

  public func leaveRoutes(groupId: String, ourDid: String, recipients: [String]) async
    -> [String: [GroupLeaveRoute]]
  {
    guard let move = await ownMove(conversationId: groupId),
      ourDid == move.old || ourDid == move.new
    else { return [:] }
    var without: Set<String> = []
    for recipient in recipients {
      if !(await hasSession(move.new, recipient)) { without.insert(recipient) }
    }
    // The second DID's frames wait minutes behind the first's, so the two never leave together
    let span = AppConstants.Mailbox.groupLeaveGapMax - AppConstants.Mailbox.groupLeaveGapMin
    let delay =
      without.isEmpty
      ? 0
      : (AppConstants.Mailbox.groupLeaveGapMin.wholeMilliseconds
        + Int64(Double(span.wholeMilliseconds) * unit()))
    var routes: [String: [GroupLeaveRoute]] = [:]
    for recipient in recipients {
      // A member with no session on the new DID may not have applied the move: they get the leave
      // from the old DID too
      routes[recipient] =
        without.contains(recipient)
        ? [GroupLeaveRoute(did: move.old), GroupLeaveRoute(did: move.new, delay: delay)]
        : [GroupLeaveRoute(did: move.new)]
    }
    return routes
  }

  private func groupConversation(_ conversationId: String) async throws -> Conversation? {
    guard let record = try await conversationStore.getConversationById(conversationId) else {
      return nil
    }
    let conversation = ConversationMapper.toDomainModel(record)
    return conversation.type == .group ? conversation : nil
  }

  /// Whether `group` is still ours to move: active, with our own member row on the old DID or,
  /// when a pass was cut short after the move, already on the new one.
  private func groupIsOurs(_ group: Conversation, _ move: Move) async -> Bool {
    guard group.status == .active,
      let own = try? await groupMemberStore.getOurGroupDid(groupId: group.id)
    else { return false }
    return own == move.old || own == move.new
  }

  /// The group moves as soon as the rebinds left: our member row, what we sent and what is queued
  /// from the old DID, the participants (rebuilt from the member table) and the marks, in one
  /// transaction under the roster lock. A member who has a session on the new DID is owed a resend
  /// of what left from the old one in between; the others are owed it when their session appears
  /// (`unansweredMembers`). A group we left before it moved lets the mailbox go, once nothing is
  /// queued from it.
  private func confirmGroup(_ rotation: MailboxRecord, _ group: Conversation) async {
    guard let move = Move(rotation) else { return }
    guard await groupIsOurs(group, move) else {
      await undo(move, conversationId: group.id)
      return
    }
    guard let members = try? await groupMemberStore.getOtherMemberDids(groupId: group.id) else {
      return
    }
    var answered: [String] = []
    for member in members {
      if await hasSession(move.new, member) { answered.append(member) }
    }
    let span =
      AppConstants.Mailbox.groupRotationCloseMax - AppConstants.Mailbox.groupRotationCloseMin
    let delay =
      AppConstants.Mailbox.groupRotationCloseMin.wholeMilliseconds
      + Int64(Double(span.wholeMilliseconds) * unit())
    do {
      try await rosterLock.withLock {
        try await transaction {
          // A pass cut short after the row moved finds it moved, and only finishes
          if try await groupMemberStore.getOurGroupDid(groupId: group.id) == move.old {
            try await groupMemberStore.moveDid(
              groupId: group.id, from: move.old, to: move.new, at: now())
          }
          try await messageStore.rebindSender(
            conversationId: group.id, from: move.old, to: move.new)
          try await groupMemberStore.reownRemoveOutbox(
            groupId: group.id, from: move.old, to: move.new)
          try await rebuildGroupParticipants(
            conversationStore: conversationStore, groupMemberStore: groupMemberStore,
            groupId: group.id, from: move.old, to: move.new)
          try await lists.moved(old: move.old, new: move.new)
          for member in members { await moveMarks(member, move.old, move.isBack ? nil : move.new) }
          for member in answered { await oweResend(move.new, member) }
          try await confirm(move, closeOldAt: now() + delay)
        }
      }
      // Outside the lock, which it takes itself
      await settleAdmin(group.id)
      await settleLists(move.new)
      await sendMovedLists()
    } catch {
      log.warning("A moved group was not recorded yet: \(errorTypeName(error))")
    }
  }

  private struct Moving {
    let peerDid: String
    let conversation: Conversation

    func participants(movedTo did: String) -> String {
      ConversationMapper.serializeParticipants(
        conversation.participants.map { participant in
          var participant = participant
          if participant.isCurrentUser { participant.userId = did }
          return participant
        })
    }
  }

  private func chat(_ conversationId: String) async throws -> Moving? {
    guard let record = try await conversationStore.getConversationById(conversationId) else {
      return nil
    }
    let conversation = ConversationMapper.toDomainModel(record)
    guard let peer = conversation.participants.first(where: { !$0.isCurrentUser }) else {
      return nil
    }
    return Moving(peerDid: peer.userId, conversation: conversation)
  }
}
