import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// What the engine needs to put the marks of a mailbox on without waking its link: whether the link
/// is up, and the due time of the renewal kept on the mailbox's row, in epoch milliseconds (nil for a
/// DID that is no mailbox).
public struct PayMailboxRenewal: Sendable {
  let isUp: @Sendable (String) -> Bool
  let dueAt: @Sendable (String) async throws -> Int64?
  let setDue: @Sendable (String, Int64) async throws -> Void

  public init(
    isUp: @escaping @Sendable (String) -> Bool,
    dueAt: @escaping @Sendable (String) async throws -> Int64?,
    setDue: @escaping @Sendable (String, Int64) async throws -> Void
  ) {
    self.isUp = isUp
    self.dueAt = dueAt
    self.setDue = setDue
  }
}

extension MediatorSession {
  /// The month by the mediator's clock when this phone's says `now`, and the day the next one opens.
  func payWindow(now: Int64) -> PayWindow? {
    pay.flatMap { pay in
      PayWindow(epoch: pay.epoch, nextFrom: pay.nextFrom)?.at(now, aheadMillis: pay.aheadMillis)
    }
  }
}

/// Keeps the wallet stocked with tokens (`docs/protocols/pay.md`): when a session opens it asks the
/// issuer for the batch of each month the wallet lacks, this one and, from 7 days before it
/// starts, the next.
///
/// A first activation asks at once; a renewal waits a random time up to 6 hours, so the first of
/// the month does not bring every subscriber to the issuer together. `not_entitled` stops the
/// asking and sets `lapse` for the banner; nothing is deleted. Whistle sessions never reach it.
public final class PayEngine: Sendable {
  private let store: PayStore
  private let issuer: PayIssuer
  private let currentSession: @Sendable () -> MediatorSession?
  private let lapse: PayLapse
  private let enforce: PayEnforce
  private let funder: PayFunder
  private let renewal: PayMailboxRenewal?
  private let notBefore: PayNotBefore
  private let paidThrough: PayPaidThrough
  private let hold: PayMarkHold
  private let nowMillis: @Sendable () -> Int64
  private let sleep: @Sendable (Duration) async throws -> Void
  private let jitter: @Sendable (ClosedRange<Int64>) -> Int64
  private let devices: any PayDevices
  private let given: PayGiven
  private let tokensTaken: @Sendable () async -> Void
  /// Asks for the marks of our open invites, without waiting for them.
  private let markInvites: @Sendable () -> Void
  private let chats: @Sendable (Int64) async throws -> [PayActiveChat]
  private let catchUpLock = AsyncLock()
  /// Whether a catch-up of the chats waits or runs in this process.
  private let catchingUp = OSAllocatedUnfairLock(initialState: false)
  private let giveLock = AsyncLock()
  private let issueLock = AsyncLock()
  private let log: NyxLog
  /// Tells the screens that a batch arrived, or that the issuer said a month is used up.
  let changed = SubscriptionSignal()

  init(
    store: PayStore, issuer: PayIssuer, session: @escaping @Sendable () -> MediatorSession?,
    lapse: PayLapse,
    funder: PayFunder, preferences: any AutoDownloadPreferences,
    nowMillis: @escaping @Sendable () -> Int64,
    sleep: @escaping @Sendable (Duration) async throws -> Void,
    jitter: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { .random(in: $0) },
    renewal: PayMailboxRenewal? = nil, devices: any PayDevices = PayAlone(),
    tokensTaken: @escaping @Sendable () async -> Void = {},
    markInvites: @escaping @Sendable () -> Void = {},
    chats: @escaping @Sendable (Int64) async throws -> [PayActiveChat] = { _ in [] },
    log: NyxLog = NyxLog(.pay)
  ) {
    self.devices = devices
    self.tokensTaken = tokensTaken
    self.markInvites = markInvites
    self.chats = chats
    given = PayGiven(preferences: preferences)
    self.renewal = renewal
    self.store = store
    self.issuer = issuer
    self.currentSession = session
    self.lapse = lapse
    self.funder = funder
    notBefore = PayNotBefore(preferences: preferences)
    paidThrough = PayPaidThrough(preferences: preferences)
    hold = PayMarkHold(preferences: preferences, nowMillis: nowMillis)
    enforce = PayEnforce(preferences: preferences)
    self.nowMillis = nowMillis
    self.sleep = sleep
    self.jitter = jitter
    self.log = log
  }

  /// Whether the issuer ended the subscription, for the banner.
  public var isLapsed: Bool { lapse.isLapsed }

  /// Whether this device is linked to another that holds the subscription.
  var isLinked: Bool {
    get async { !(await devices.isMain()) }
  }

  /// The month by the mediator's clock and the day the next one opens, or nil while no connection
  /// says.
  private var window: PayWindow? { currentSession()?.payWindow(now: nowMillis()) }

  private var month: PayEpoch { window?.epoch ?? PayEpoch(unixMillis: nowMillis()) }

  /// Whether the mediator of the last session refuses unmarked forwards.
  public var isEnforced: Bool { enforce.isEnforced }

  /// Keeps a code the person typed and asks the issuer for the current month's batch with that
  /// code alone, so the answer says whether this code is paid for. A refused code is forgotten and
  /// leaves the lapse flag as it was; an answer that is neither leaves the code for the next
  /// session. A code that was refused, or not answered at all, says nothing of the months used up,
  /// which stay remembered.
  public func redeem(code: String, kind: PayCodeKind) async -> RedeemResult {
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .empty }
    guard await devices.isMain() else { return .refused }
    do {
      try await store.addCode(trimmed, kind: kind.rawValue)
    } catch {
      log.warning("A code was not kept (\(errorTypeName(error)))")
      return .unknown
    }
    // A lapse spoke of the credentials before this one, and would stop the retry of a lost answer
    let wasLapsed = lapse.isLapsed
    lapse.set(false)
    // Nor do the batches used up under the others say anything of this code
    let current = month
    let wasUsedUp = [current, current.next].filter { paidThrough.isUsedUp($0.id) }
    forgetUsedUp(current)
    let putBack = { [paidThrough] in
      for epoch in wasUsedUp { paidThrough.setUsedUp(true, epoch: epoch.id) }
    }
    guard let session = currentSession(), session.features.contains(.pay) else {
      putBack()
      return .unknown
    }
    do {
      let outcome = try await issue(
        epoch: current, only: PayCredential(kind: kind.rawValue, value: trimmed))
      switch outcome {
      case .issued:
        await sessionOpened(immediate: true)
        return .accepted
      case .lapsed:
        lapse.set(wasLapsed)
        putBack()
        try await store.dropCode(trimmed, kind: kind.rawValue)
        return .refused
      case .notYet:
        return .notYet
      case .alreadyIssued:
        return .alreadyIssued
      case .later, .retry, .noCredential, nil:
        putBack()
        return .unknown
      }
    } catch {
      putBack()
      log.warning("A code was not redeemed (\(errorTypeName(error)))")
      return .unknown
    }
  }

  /// Clears the lapse and asks for the batches again at once, with none of the waits of a renewal:
  /// a new credential has arrived, an activation code or a purchase the store lane restored, and the person
  /// is waiting for it. With no session the next one asks, which a lapse would stop.
  public func resume() async {
    lapse.set(false)
    // A `too_early` hold would otherwise outlive the credential that was just brought
    let current = month
    notBefore.clear(key: current.id)
    notBefore.clear(key: current.next.id)
    notBefore.clear(key: Self.unpaidKey(current.next))
    forgetUsedUp(current)
    await sessionOpened(immediate: true)
  }

  /// A new credential may give a batch where the others had theirs.
  private func forgetUsedUp(_ current: PayEpoch) {
    for epoch in [current, current.next] {
      paidThrough.setUsedUp(false, epoch: epoch.id)
      notBefore.clear(key: Self.usedUpKey(epoch))
    }
  }

  /// One pass for the connection that is up: the batches the wallet lacks, each asked for after its
  /// wait, or at once when `immediate`, which leaves the renewal of the funding to the next
  /// session. Returns when they are done, the issuer said `not_entitled`, or the caller is
  /// cancelled. A failure ends the pass quietly; the next session tries again.
  ///
  /// The marks nothing has asked for yet are caught up with the tokens the wallet holds already,
  /// before any wait, and some hours after each batch that arrives (`PayMarkHold`).
  public func sessionOpened(immediate: Bool = false) async {
    catchUp()
    await issueAndRenew(immediate: immediate)
    await giveToDevices()
  }

  /// Runs `sessionOpened` again each time a month turns while the session is open, and `turned` with
  /// it. It waits the random time `markChats` waits on the first day, so the phones with an open
  /// session do not all ask at midnight. The month is the mediator's while a connection is up. The
  /// clock is looked at every `monthCheck`, as a wait does not count the time a phone sleeps, and
  /// every minute while this phone's is ahead. Ends when it is cancelled.
  public func followMonths(turned: @Sendable () -> Void) async {
    var epoch = month
    do {
      while true {
        let current = month
        if current == epoch.next {
          let wait = chatsWait(current, now: nowMillis())
          if wait > 0 { try await sleep(.milliseconds(wait)) }
          turned()
          await sessionOpened()
        }
        epoch = current
        let left = current.next.startMillis - nowMillis()
        try await sleep(.milliseconds(min(max(left, Self.minute), Self.monthCheck)))
      }
    } catch {
      return
    }
  }

  private func chatsWait(_ epoch: PayEpoch, now: Int64) -> Int64 {
    notBefore.waitMillis(
      key: "chats-" + epoch.id, delayMillis: jitter(1...Self.catchUpSpread), now: now)
  }

  /// The marks the wallet can pay for and that nothing has asked for yet: a new month, a restore, a
  /// batch. Nobody waits for them.
  private func catchUp() {
    markInvites()
    let starts = catchingUp.withLock { running in
      defer { running = true }
      return !running
    }
    guard starts else { return }
    Task {
      defer { catchingUp.withLock { $0 = false } }
      if (try? await awaitHold()) == true { markInvites() }
      await markChats()
    }
  }

  /// Waits the hold of a batch out and says whether there was anything to wait for. Looks at the clock
  /// every `monthCheck`, like `followMonths`.
  private func awaitHold() async throws -> Bool {
    var waited = false
    for _ in 0...(PayMarkHold.longest / Self.monthCheck) {
      let left = hold.left
      if left == 0 { break }
      try await sleep(.milliseconds(min(left, Self.monthCheck)))
      waited = true
    }
    return waited
  }

  /// Marks for this month our own DID and the peers' of every chat with traffic in this month or the
  /// last, most recent first, when they have no mark yet, and leaves `chatReserve` tokens for new
  /// contacts. The chats come from the chat tables, so it works when the marks of last month are
  /// gone. On the first day of a month it waits a random time of up to `catchUpSpread`, drawn once;
  /// on any other day it starts at once, and never during the hold of a batch. Chats on a mailbox are
  /// left to `renewMailbox`.
  func markChats() async {
    do {
      try await catchUpLock.withLock {
        guard canFund, hold.left == 0 else { return }
        let epoch = month
        var missing: [String] = []
        for chat in try await chats(epoch.previous.startMillis) {
          if try await socket(of: chat) != .main { continue }
          for did in try await unmarked([chat.own] + chat.peers, epoch) where !missing.contains(did)
          {
            missing.append(did)
          }
        }
        let due = Array(missing.prefix(try await spareTokens(epoch, on: .main)))
        if due.isEmpty { return }
        let now = nowMillis()
        if now - epoch.startMillis < Self.day {
          let wait = chatsWait(epoch, now: now)
          if wait > 0 { try await sleep(.milliseconds(wait)) }
        }
        for start in stride(from: 0, to: due.count, by: PayFundCodec.maxItems) {
          if start > 0 { try await sleep(Self.frameGap) }
          guard canFund, month == epoch else { return }
          await funder.mark(
            Array(due[start..<min(start + PayFundCodec.maxItems, due.count)]), epoch: epoch,
            on: .main)
        }
      }
    } catch is CancellationError {
      return
    } catch {
      log.warning("The marks of the chats were not caught up (\(errorTypeName(error)))")
    }
  }

  private var canFund: Bool { currentSession()?.features.contains(.pay) == true }

  private func socket(of chat: PayActiveChat) async throws -> MarkSocket {
    try await renewal?.dueAt(chat.own) == nil ? .main : .mailbox(chat.own)
  }

  private func spareTokens(_ epoch: PayEpoch, on socket: MarkSocket) async throws -> Int {
    max(0, try await store.freeCount(epoch: epoch.id, on: socket) - Self.chatReserve)
  }

  private func unmarked(_ dids: [String], _ epoch: PayEpoch) async throws -> [String] {
    var missing: [String] = []
    for did in dids {
      if try await !store.isFunded(PayMark(did: did, kind: .in), epoch: epoch.id) {
        missing.append(did)
      }
    }
    return missing
  }

  /// `markChats` for the one chat of a mailbox, on its own link, at a random time of its own that is
  /// drawn once a month and kept under a key of its own (`PayStore.catchUpAt`). When the link is down
  /// at that time nothing is dialled: the first link up after it marks at once.
  ///
  /// The time is within `mailboxSpread` in the first week of a month, when the mailboxes of everybody
  /// catch up. Once a batch has arrived in the month only this person's do, and from the end of its
  /// hold on: spread over a day in that week, when a contact without a subscription is refused until
  /// the mark stands, and over a week after it. A time that falls in a hold is left to the first link
  /// up after the hold.
  private func markMailboxChat(_ mailboxDid: String, _ renewal: PayMailboxRenewal) async throws {
    let epoch = month
    let socket = MarkSocket.mailbox(mailboxDid)
    guard try await renewal.dueAt(mailboxDid) != nil,
      try await spareTokens(epoch, on: socket) > 0,
      let chat = try await chats(epoch.previous.startMillis).first(where: { $0.own == mailboxDid }),
      try await !unmarked(chat.peers + [mailboxDid], epoch).isEmpty
    else { return }
    let now = nowMillis()
    let due: Int64
    if let kept = try await store.catchUpAt(mailbox: mailboxDid, epoch: epoch.id) {
      due = kept
    } else {
      due = drawCatchUp(epoch, now: now)
      try await store.setCatchUpAt(due, mailbox: mailboxDid, epoch: epoch.id)
    }
    guard due - now <= Self.mailboxSpread else { return }
    if due > now { try await sleep(.milliseconds(due - now)) }
    guard renewal.isUp(mailboxDid), month == epoch, hold.left == 0 else { return }
    await funder.mark(
      try await unmarked(chat.peers + [mailboxDid], epoch), epoch: epoch, on: socket)
  }

  private func drawCatchUp(_ epoch: PayEpoch, now: Int64) -> Int64 {
    let start = epoch.startMillis
    let from = now + hold.left
    let spread =
      if now - start > PayEpoch.earlyMillis {
        min(PayEpoch.earlyMillis, epoch.next.startMillis - from)
      } else if hold.startedSince(start) {
        Self.day
      } else {
        Self.mailboxSpread
      }
    return from + jitter(0...(max(spread, 1) - 1))
  }

  /// The marks of `current` on `socket` that the next month has not and that a chat with traffic in
  /// `current` still uses, the most recent chat first.
  private func marksToRenew(_ current: PayEpoch, on socket: MarkSocket) async throws -> [PayMark] {
    var dids: [String] = []
    for chat in try await chats(current.startMillis) {
      if try await self.socket(of: chat) == socket { dids += [chat.own] + chat.peers }
    }
    return try await funder.toRenew(from: current, to: current.next, dids: dids, on: socket)
  }

  private func issueAndRenew(immediate: Bool) async {
    // A session without `pay` says payment is off
    if let session = currentSession() { enforce.set(session.pay?.enforce == true) }
    guard canFund else { return }
    do {
      let now = nowMillis()
      let window = window
      let current = window?.epoch ?? PayEpoch(unixMillis: now)
      if lapse.isLapsed, try await !liftLapse(current, now: now) { return }
      try await store.purge(before: current.id)
      let batched = epochs(try await store.epochsWithBatch())
      let pending = epochs(Set(try await store.pending().map(\.epoch)))
      // A linked device holds no credential: the main device's batch is given to it
      // A month no credential is paid into is not asked again before it starts, nor waited for, and
      // one whose batches are used up once a day
      let steps =
        await devices.isMain()
        ? PayIssuePlanner.steps(
          now: now, window: window, batched: batched, pending: pending,
          renewal: try await store.hasEverHeldBatch(), jitter: jitter
        ).filter {
          // More than a day away is a clock that was set back
          let usedUp = notBefore.waitMillis(
            key: Self.usedUpKey($0.epoch), delayMillis: 0, now: now)
          return !(1...Self.day).contains(usedUp)
            && ($0.epoch == current
              || notBefore.waitMillis(key: Self.unpaidKey($0.epoch), delayMillis: 0, now: now) == 0)
        }
        : []
      for step in steps {
        if !immediate {
          let wait = notBefore.waitMillis(
            key: step.epoch.id, delayMillis: step.delayMillis, now: nowMillis())
          try await sleep(.milliseconds(wait))
        }
        let outcome = try await issue(epoch: step.epoch, skippingBatched: true)
        switch outcome {
        case .issued:
          notBefore.clear(key: step.epoch.id)
          lapse.set(false)
          catchUp()
        case .lapsed where step.epoch == current:
          lapse.set(true)
          notBefore.hold(key: Self.lapseAskedKey, untilMillis: nowMillis() + Self.day)
          return
        case .lapsed:
          notBefore.hold(key: Self.unpaidKey(step.epoch), untilMillis: step.epoch.startMillis)
        case .notYet:
          notBefore.hold(
            key: step.epoch.id,
            untilMillis: nowMillis() + PayIssuePlanner.notYetDelay(jitter: jitter))
        case .alreadyIssued:
          notBefore.hold(key: Self.usedUpKey(step.epoch), untilMillis: nowMillis() + Self.day)
        case .later, .retry, .noCredential, nil: continue
        }
      }
      if !immediate {
        // The renewal may wait for hours, and the linked devices do not
        await giveToDevices()
        try await renewFunding(current: current, window: window, now: nowMillis(), steps: steps)
      }
    } catch is CancellationError {
      return
    } catch {
      log.warning("A batch was not asked for (\(errorTypeName(error)))")
    }
  }

  /// Ends a lapse when the wallet has the month's tokens after all, or when a purchase or a code kept
  /// here is paid again and the issuer signs for it. Neither tells the app when it comes back, so the
  /// issuer is asked about them, once a day.
  private func liftLapse(_ epoch: PayEpoch, now: Int64) async throws -> Bool {
    if try await store.tokenCount(epoch: epoch.id) == 0 {
      // More than a day away is a clock that was set back
      let held = notBefore.waitMillis(key: Self.lapseAskedKey, delayMillis: 0, now: now)
      guard await devices.isMain(), !(1...Self.day).contains(held) else { return false }
      switch try await issue(epoch: epoch, lapsed: true) {
      case .issued: catchUp()
      // Paid, though this month's batches are used up
      case .alreadyIssued:
        notBefore.hold(key: Self.usedUpKey(epoch), untilMillis: now + Self.day)
      case .noCredential, nil: return false
      case .lapsed, .later, .notYet, .retry:
        notBefore.hold(key: Self.lapseAskedKey, untilMillis: now + Self.day)
        return false
      }
    }
    lapse.set(false)
    return true
  }

  /// One run of the issuer under the issue lock, and again after the wait a rate limit asks for,
  /// which is slept with the lock free. Nil when `skippingBatched` and the epoch holds a batch by
  /// the time the lock is taken.
  private func issue(
    epoch: PayEpoch, only: PayCredential? = nil, lapsed: Bool = false, skippingBatched: Bool = false
  ) async throws -> PayIssuer.Outcome? {
    for attempt in 0..<PayIssuer.rateLimitedTries {
      let outcome = try await issueLock.withLock { () -> PayIssuer.Outcome? in
        if skippingBatched, try await store.epochsWithBatch().contains(epoch.id) { return nil }
        let outcome = try await issuer.issue(epoch: epoch, only: only, lapsed: lapsed)
        if outcome == .issued { hold.start(jitter: jitter) }
        return outcome
      }
      guard case .retry(let seconds) = outcome else {
        if outcome == .issued || outcome == .alreadyIssued { changed.send() }
        return outcome
      }
      if attempt < PayIssuer.rateLimitedTries - 1 { try await sleep(.seconds(seconds)) }
    }
    return .later
  }

  /// Gives each linked device the tokens it needs of this month and the next, out of the batch this
  /// main device holds (navia's `docs/protocol.md`, 7.7, `tokens`). What a device needs is read
  /// from the marks this device has set, as a linked device marks the same chats with DIDs of its
  /// own, and never less than `TokenShares.minNeed`; the main device keeps the part its own need
  /// asks for. It tops up on every call, by what the device is still owed. A lapsed subscription
  /// gives nothing more, so the linked devices run out with the month. The tokens leave the wallet
  /// before the item is queued: the queue is durable, and a token given twice would only be
  /// refused as spent.
  public func giveToDevices() async {
    guard !lapse.isLapsed, await devices.isMain() else { return }
    let linked = await devices.linked()
    if linked.isEmpty { return }
    do {
      try await giveLock.withLock {
        let current = month
        for epoch in [current, current.next] {
          let need = TokenShares.need(markedDids: try await store.markedDidCount(epoch: epoch.id))
          let alreadyGiven = linked.reduce(0) { $0 + given.count(device: $1, epoch: epoch.id) }
          let pool = try await store.freeCount(epoch: epoch.id) + alreadyGiven
          let needs = Dictionary(uniqueKeysWithValues: linked.map { ($0, need) })
          let targets = TokenShares.targets(pool: pool, mainNeed: need, needs: needs)
          for device in linked {
            let count = TokenShares.delta(
              target: targets[device] ?? 0, given: given.count(device: device, epoch: epoch.id),
              free: try await store.freeCount(epoch: epoch.id))
            if count == 0 { continue }
            let tokens = try await store.takeFree(epoch: epoch.id, count: count)
            if tokens.isEmpty { continue }
            given.set(
              given.count(device: device, epoch: epoch.id) + tokens.count, device: device,
              epoch: epoch.id)
            await devices.send(to: device, TokenItems.items(epoch: epoch.id, tokens: tokens))
          }
        }
      }
    } catch {
      log.warning("Tokens were not given to the linked devices (\(errorTypeName(error)))")
    }
  }

  /// The tokens the main device gave this linked device (`tokens`). Only a linked device takes
  /// them, and only for the month it is in or the next; they go into the wallet as if issued here,
  /// and the chats that waited for a token try again.
  ///
  /// - Throws: what storing them throws, so that the frame that brought them is not acknowledged.
  public func take(_ tokens: GivenTokens) async throws {
    guard !(await devices.isMain()) else { return }
    let current = month
    guard [current.id, current.next.id].contains(tokens.epoch) else { return }
    // The first of a month follow a purchase as closely as a batch does
    if try await store.tokenCount(epoch: tokens.epoch) == 0 { hold.start(jitter: jitter) }
    try await store.addTokens(epoch: tokens.epoch, tokens: tokens.tokens)
    catchUp()
    changed.send()
    await tokensTaken()
  }

  /// Called when the link of `mailboxDid` has just come up. First the renewal of its marks for the next
  /// month, once a due time of its own has passed: drawn at random in the 7 days before the month
  /// turns, and kept on the mailbox's row; a link that comes up before it waits for its next time up.
  /// Then the marks its chat still lacks this month, which may wait and so never hold the renewal back.
  /// No link is woken for either, so the mailboxes are not dialled one after the other for their marks.
  /// The caller cancels the call before for the same mailbox.
  public func renewMailbox(_ mailboxDid: String) async {
    guard !lapse.isLapsed, let renewal, renewal.isUp(mailboxDid), canFund else { return }
    do {
      try await renewMarks(of: mailboxDid, renewal)
      try await markMailboxChat(mailboxDid, renewal)
    } catch is CancellationError {
      return
    } catch {
      log.warning("The marks of a mailbox were not renewed (\(errorTypeName(error)))")
    }
  }

  private func renewMarks(of mailboxDid: String, _ renewal: PayMailboxRenewal) async throws {
    let now = nowMillis()
    let window = window
    let current = window?.epoch ?? PayEpoch(unixMillis: now)
    let opens = PayIssuePlanner.nextOpensMillis(window: window, current: current)
    let closes = current.next.startMillis
    guard now >= opens, now < closes, hold.left == 0,
      try await store.tokenCount(epoch: current.next.id) > 0,
      var due = try await renewal.dueAt(mailboxDid),
      case let marks = try await marksToRenew(current, on: .mailbox(mailboxDid)), !marks.isEmpty
    else { return }
    if due < opens {
      due = opens + jitter(0...(closes - opens - 1))
      try await renewal.setDue(mailboxDid, due)
    }
    if now >= due {
      _ = await funder.renew(marks, to: current.next, on: .mailbox(mailboxDid))
    }
  }

  /// From the day the next month's tokens are taken, puts the marks of this month that chats still use
  /// on the next one, after the hold of a batch and the wait of a renewal unless the batch of the next
  /// month was just asked for after one.
  private func renewFunding(
    current: PayEpoch, window: PayWindow?, now: Int64, steps: [PayIssueStep]
  ) async throws {
    guard now >= PayIssuePlanner.nextOpensMillis(window: window, current: current),
      try await store.tokenCount(epoch: current.next.id) > 0
    else { return }
    _ = try await awaitHold()
    // A phone restored from a backup has none of this month's marks to renew until its chats are
    // asked for
    await markChats()
    if try await marksToRenew(current, on: .main).isEmpty { return }
    let delay = PayIssuePlanner.renewalFundingDelay(
      jitter: jitter,
      alreadyWaited: steps.contains { $0.epoch == current.next && $0.delayMillis > 0 })
    let key = "fund-" + current.next.id
    try await sleep(
      .milliseconds(notBefore.waitMillis(key: key, delayMillis: delay, now: nowMillis())))
    let marks = try await marksToRenew(current, on: .main)
    if await funder.renew(marks, to: current.next, on: .main) == .funded {
      notBefore.clear(key: key)
    }
  }

  private func epochs(_ ids: Set<String>) -> Set<PayEpoch> {
    Set(ids.compactMap(PayEpoch.init(id:)))
  }

  /// The tokens the catch-up of the chats leaves for new contacts.
  static let chatReserve = 32
  static let catchUpSpread = Int64(10 * 60 * 1000)
  static let mailboxSpread = Int64(60 * 60 * 1000)
  static let monthCheck = Int64(60 * 60 * 1000)
  /// The mediator takes 10 `fund` frames a minute; the rest are left to the messages of that minute.
  static let frameGap = Duration.seconds(10)
  private static let day = Int64(24 * 60 * 60 * 1000)
  private static let minute = Int64(60 * 1000)
  private static let lapseAskedKey = "lapse-asked"

  private static func unpaidKey(_ epoch: PayEpoch) -> String { "unpaid-" + epoch.id }

  private static func usedUpKey(_ epoch: PayEpoch) -> String { "used-up-" + epoch.id }
}
