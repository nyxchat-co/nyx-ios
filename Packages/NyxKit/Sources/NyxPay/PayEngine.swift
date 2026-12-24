import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// What the engine needs to renew the marks of a mailbox without waking its link: whether the link
/// is up, and the due time kept on the mailbox's row, in epoch milliseconds (nil for a DID that is
/// no mailbox).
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
  private let nowMillis: @Sendable () -> Int64
  private let sleep: @Sendable (Duration) async throws -> Void
  private let jitter: @Sendable (ClosedRange<Int64>) -> Int64
  private let devices: any PayDevices
  private let given: PayGiven
  private let tokensTaken: @Sendable () async -> Void
  /// Asks for the marks of our open invites, without waiting for them.
  private let markInvites: @Sendable () -> Void
  private let giveLock = AsyncLock()
  private let issueLock = AsyncLock()
  private let log: NyxLog

  init(
    store: PayStore, issuer: PayIssuer, session: @escaping @Sendable () -> MediatorSession?,
    lapse: PayLapse,
    funder: PayFunder, preferences: any AutoDownloadPreferences,
    nowMillis: @escaping @Sendable () -> Int64,
    sleep: @escaping @Sendable (Duration) async throws -> Void,
    jitter: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { .random(in: $0) },
    renewal: PayMailboxRenewal? = nil, devices: any PayDevices = PayAlone(),
    tokensTaken: @escaping @Sendable () async -> Void = {},
    markInvites: @escaping @Sendable () -> Void = {}, log: NyxLog = NyxLog(.pay)
  ) {
    self.devices = devices
    self.tokensTaken = tokensTaken
    self.markInvites = markInvites
    given = PayGiven(preferences: preferences)
    self.renewal = renewal
    self.store = store
    self.issuer = issuer
    self.currentSession = session
    self.lapse = lapse
    self.funder = funder
    notBefore = PayNotBefore(preferences: preferences)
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

  /// Whether the mediator of the last session refuses unmarked forwards.
  public var isEnforced: Bool { enforce.isEnforced }

  /// Keeps a code the person typed and asks the issuer for the current month's batch with that
  /// code alone, so the answer says whether this code is paid for. A refused code is forgotten and
  /// leaves the lapse flag as it was; an answer that is neither leaves the code for the next
  /// session.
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
    guard let session = currentSession(), session.features.contains(.pay) else { return .unknown }
    do {
      let window = session.pay.flatMap { PayWindow(epoch: $0.epoch, nextFrom: $0.nextFrom) }
      let current = window?.epoch ?? PayEpoch(unixMillis: nowMillis())
      let outcome = try await issue(
        epoch: current, only: PayCredential(kind: kind.rawValue, value: trimmed))
      switch outcome {
      case .issued:
        await sessionOpened(immediate: true)
        return .accepted
      case .lapsed:
        lapse.set(wasLapsed)
        try await store.dropCode(trimmed, kind: kind.rawValue)
        return .refused
      case .notYet:
        return .notYet
      case .alreadyIssued:
        lapse.set(wasLapsed)
        return .alreadyIssued
      case .later, .retry, .noCredential, nil:
        return .unknown
      }
    } catch {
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
    let current =
      currentSession()?.pay.flatMap { PayWindow(epoch: $0.epoch, nextFrom: $0.nextFrom) }?.epoch
      ?? PayEpoch(unixMillis: nowMillis())
    notBefore.clear(key: current.id)
    notBefore.clear(key: current.next.id)
    notBefore.clear(key: Self.unpaidKey(current.next))
    await sessionOpened(immediate: true)
  }

  /// One pass for the connection that is up: the batches the wallet lacks, each asked for after its
  /// wait, or at once when `immediate`, which leaves the renewal of the funding to the next
  /// session. Returns when they are done, the issuer said `not_entitled`, or the caller is
  /// cancelled. A failure ends the pass quietly; the next session tries again.
  ///
  /// The invites that are still open get their marks with the tokens the wallet holds already, before
  /// any wait, and again with each batch that arrives.
  public func sessionOpened(immediate: Bool = false) async {
    markInvites()
    await issueAndRenew(immediate: immediate)
    await giveToDevices()
  }

  private func issueAndRenew(immediate: Bool) async {
    // A session without `pay` says payment is off
    if let session = currentSession() { enforce.set(session.pay?.enforce == true) }
    guard !lapse.isLapsed, let session = currentSession(), session.features.contains(.pay)
    else { return }
    do {
      let now = nowMillis()
      let window = session.pay.flatMap { PayWindow(epoch: $0.epoch, nextFrom: $0.nextFrom) }
      let current = window?.epoch ?? PayEpoch(unixMillis: now)
      try await store.purge(before: current.id)
      let batched = epochs(try await store.epochsWithBatch())
      let pending = epochs(Set(try await store.pending().map(\.epoch)))
      // A linked device holds no credential: the main device's batch is given to it
      // A month no credential is paid into is not asked again before it starts, nor waited for
      let steps =
        await devices.isMain()
        ? PayIssuePlanner.steps(
          now: now, window: window, batched: batched, pending: pending,
          renewal: try await store.hasEverHeldBatch(), jitter: jitter
        ).filter {
          $0.epoch == current
            || notBefore.waitMillis(key: Self.unpaidKey($0.epoch), delayMillis: 0, now: now) == 0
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
          markInvites()
        case .lapsed where step.epoch == current:
          lapse.set(true)
          return
        case .lapsed:
          notBefore.hold(key: Self.unpaidKey(step.epoch), untilMillis: step.epoch.startMillis)
        case .notYet:
          notBefore.hold(
            key: step.epoch.id,
            untilMillis: nowMillis() + PayIssuePlanner.notYetDelay(jitter: jitter))
        case .later, .retry, .alreadyIssued, .noCredential, nil: continue
        }
      }
      if !immediate {
        try await renewFunding(current: current, window: window, now: nowMillis(), steps: steps)
      }
    } catch is CancellationError {
      return
    } catch {
      log.warning("A batch was not asked for (\(errorTypeName(error)))")
    }
  }

  /// One run of the issuer under the issue lock, and again after the wait a rate limit asks for,
  /// which is slept with the lock free. Nil when `skippingBatched` and the epoch holds a batch by
  /// the time the lock is taken.
  private func issue(epoch: PayEpoch, only: PayCredential? = nil, skippingBatched: Bool = false)
    async throws -> PayIssuer.Outcome?
  {
    for attempt in 0..<PayIssuer.rateLimitedTries {
      let outcome = try await issueLock.withLock { () -> PayIssuer.Outcome? in
        if skippingBatched, try await store.epochsWithBatch().contains(epoch.id) { return nil }
        return try await issuer.issue(epoch: epoch, only: only)
      }
      guard case .retry(let seconds) = outcome else { return outcome }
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
        let current = PayEpoch(unixMillis: nowMillis())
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
  public func take(_ tokens: GivenTokens) async {
    guard !(await devices.isMain()) else { return }
    let current = PayEpoch(unixMillis: nowMillis())
    guard [current.id, current.next.id].contains(tokens.epoch) else { return }
    do {
      try await store.addTokens(epoch: tokens.epoch, tokens: tokens.tokens)
    } catch {
      log.warning("Given tokens were not kept (\(errorTypeName(error)))")
      return
    }
    markInvites()
    await tokensTaken()
  }

  /// The marks of `mailboxDid` are put on the next month, once its link is up for another reason
  /// and a due time of its own has passed: drawn at random over what is left of the 7 days before
  /// the month turns, and kept on the mailbox's row. The funder never wakes a link, so the
  /// mailboxes are not dialled one after the other for their marks. A link that went down meanwhile
  /// leaves the marks for its next time up.
  public func renewMailbox(_ mailboxDid: String) async {
    guard !lapse.isLapsed, let renewal, renewal.isUp(mailboxDid), let session = currentSession(),
      session.features.contains(.pay)
    else { return }
    do {
      let now = nowMillis()
      let window = session.pay.flatMap { PayWindow(epoch: $0.epoch, nextFrom: $0.nextFrom) }
      let current = window?.epoch ?? PayEpoch(unixMillis: now)
      let opens = PayIssuePlanner.nextOpensMillis(window: window, current: current)
      let closes = current.next.startMillis
      guard now >= opens, now < closes, var due = try await renewal.dueAt(mailboxDid) else {
        return
      }
      if due < opens {
        due = now + jitter(0...(closes - now - 1))
        try await renewal.setDue(mailboxDid, due)
      }
      if due > now { try await sleep(.milliseconds(due - now)) }
      guard renewal.isUp(mailboxDid) else { return }
      _ = await funder.renew(
        from: current, to: current.next, mailboxes: [mailboxDid], includeMain: false)
    } catch is CancellationError {
      return
    } catch {
      log.warning("The marks of a mailbox were not renewed (\(errorTypeName(error)))")
    }
  }

  /// From the day the next month's tokens are taken, puts the marks of this month on the next one,
  /// after the wait of a renewal unless the batch of the next month was just asked for after one.
  private func renewFunding(
    current: PayEpoch, window: PayWindow?, now: Int64, steps: [PayIssueStep]
  ) async throws {
    guard now >= PayIssuePlanner.nextOpensMillis(window: window, current: current) else { return }
    let delay = PayIssuePlanner.renewalFundingDelay(
      jitter: jitter,
      alreadyWaited: steps.contains { $0.epoch == current.next && $0.delayMillis > 0 })
    let key = "fund-" + current.next.id
    try await sleep(.milliseconds(notBefore.waitMillis(key: key, delayMillis: delay, now: now)))
    if await funder.renew(from: current, to: current.next) == .funded {
      notBefore.clear(key: key)
    }
  }

  private func epochs(_ ids: Set<String>) -> Set<PayEpoch> {
    Set(ids.compactMap(PayEpoch.init(id:)))
  }

  private static func unpaidKey(_ epoch: PayEpoch) -> String { "unpaid-" + epoch.id }
}
