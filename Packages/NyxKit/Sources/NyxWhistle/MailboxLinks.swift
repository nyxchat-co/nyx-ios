import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxOnion
import NyxProtocol
import NyxTor
import os

/// What the scheduler of the hot set learns of the links: a frame crossed one, or a send needs one.
/// Both are calls that must not wait, so an implementation hands the work on.
public protocol MailboxLinkActivity: Sendable {
  /// A frame crossed the link of `mailboxDid`, either way.
  func frame(_ mailboxDid: String)

  /// A send is about to use the link of `mailboxDid`.
  func sending(_ mailboxDid: String)
}

/// The mailbox `did` has had everything the mediator held for it when its link authenticated, at
/// `since`.
public struct QuietMailbox: Sendable, Equatable {
  public let did: String
  public let since: Int64
}

/// The owner of the mailbox links of the maximum anonymity mode (`docs/protocols/mailboxes.md`):
/// one `WhistleLink` of kind `.mailbox` per mailbox DID, made when something first asks for it, each
/// on its own Tor isolation key (the mailbox DID) and its own socket. Nothing is shared between two
/// mailboxes: not a socket, not a circuit, not a control frame. Like `WhistleLinks` it holds no
/// reference to the main socket and reaches the network only through the `WhistleSocketFactory`.
///
/// A link dials only for a reason: a send, a wake, a pin. This owner starts none by itself. What
/// decides which mailboxes to open, in what order and how many at once (the hot set, the sweep) is
/// the scheduler's, and it asks through `wake(_:)` and `pin(_:)`.
///
/// Lifecycle. The links live with the session: `onSessionOpen()` starts following the app's
/// visibility and `onSessionClosed()` retires every origin, closes every socket and stops Tor. In
/// the background the links close once the `delivered` receipts held for them have been written,
/// and a pin is kept for the foreground. A wake that comes meanwhile is not, so that no mailbox
/// dials with the main account at the return.
///
/// Sends never wait on their caller. A send into a link that is not authenticated packs nothing,
/// wakes the link and answers `AckResult.notConnected`; the row stays queued and the link, once
/// authenticated, hands what its conversation queued to `MailboxRegistry.onLinkUp(mailboxDid:)`. A
/// mailbox never falls back to the main socket or to clearnet: when Tor or its link fails, the
/// message waits.
public final class MailboxLinks: MailboxChannel, WhistleSession, Sendable {
  private let tor: any WhistleTor
  private let bridges: @Sendable () async throws -> TorBridgeChoice
  private let sockets: any WhistleSocketFactory
  private let pow: any PowSolver
  private let navia: any WhistleNavia
  private let deliveries: any InboundDeliveries
  private let visibility: any WhistleVisibility
  private let registry: @Sendable () -> any MailboxRegistry
  private let receipts: any DeliveredReceiptQueue
  private let payFunding: @Sendable () -> (any PayFunding)?
  private let mediatorDID: String
  private let clock: any Clock<Duration>
  private let wallClock: any NyxClock
  private let randomUnit: @Sendable () -> Double

  /// Where the links that waited for Tor together take their gaps.
  private let spreadLine: SpreadLine
  private let closedRefusal: any ClosedRefusal
  private let closedDestination: @Sendable (String) async -> Void
  private let maximum: @Sendable () -> Bool
  private let log: NyxLog

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let authenticated = EventBroadcast<String>()
  private let quieted = EventBroadcast<QuietMailbox>()
  private let sessionOpens = EventBroadcast<Void>()

  private struct State {
    var links: [String: WhistleLink] = [:]
    var sessionOpen = false
    var sessionTask: Task<Void, Never>?
    var torAsk: Task<Void, Never>?
    var activity: (any MailboxLinkActivity)?
    /// The mailboxes a call is engaged on, with how many calls hold each: their links stay up in
    /// the background.
    var callHolds: [String: Int] = [:]
    /// The task of each mailbox that keeps its ring verifier set on the mediator.
    var callAuths: [String: Task<Void, Never>] = [:]
    /// The mailboxes whose turn after an act on several chats has not come (`spread`), each with
    /// the task that ends its wait.
    var turns: [String: Task<Void, Never>] = [:]
    /// The turn made last, which the next one waits for.
    var lastTurn: Task<Void, Never>?
    /// Those of them whose link something held back would have brought up.
    var owedAtTurn: Set<String> = []
  }

  /// The links of the app's session over Tor.
  public convenience init(
    tor: any WhistleTor,
    bridges: @escaping @Sendable () async throws -> TorBridgeChoice,
    sockets: any WhistleSocketFactory,
    navia: NaviaManager,
    deliveries: any InboundDeliveries,
    visibility: any WhistleVisibility,
    registry: @escaping @Sendable () -> any MailboxRegistry,
    receipts: any DeliveredReceiptQueue,
    payFunding: @escaping @Sendable () -> (any PayFunding)? = { nil },
    mediatorDID: String,
    maximum: @escaping @Sendable () -> Bool,
    spreadLine: SpreadLine,
    closedRefusal: any ClosedRefusal,
    closedDestination: @escaping @Sendable (String) async -> Void
  ) {
    self.init(
      tor: tor, bridges: bridges, sockets: sockets, pow: UniffiPowSolver(), navia: navia,
      deliveries: deliveries, visibility: visibility, registry: registry, receipts: receipts,
      payFunding: payFunding, mediatorDID: mediatorDID, clock: ContinuousClock(),
      wallClock: SystemClock(),
      randomUnit: { Double.random(in: 0...1) }, log: NyxLog(.whistles), maximum: maximum,
      spreadLine: spreadLine, closedRefusal: closedRefusal, closedDestination: closedDestination)
  }

  init(
    tor: any WhistleTor,
    bridges: @escaping @Sendable () async throws -> TorBridgeChoice,
    sockets: any WhistleSocketFactory,
    pow: any PowSolver,
    navia: any WhistleNavia,
    deliveries: any InboundDeliveries,
    visibility: any WhistleVisibility,
    registry: @escaping @Sendable () -> any MailboxRegistry,
    receipts: any DeliveredReceiptQueue,
    payFunding: @escaping @Sendable () -> (any PayFunding)? = { nil },
    mediatorDID: String,
    clock: any Clock<Duration>,
    wallClock: any NyxClock,
    randomUnit: @escaping @Sendable () -> Double,
    log: NyxLog,
    maximum: @escaping @Sendable () -> Bool = { true },
    spreadLine: SpreadLine? = nil,
    closedRefusal: any ClosedRefusal = NoClosedRefusal(),
    closedDestination: @escaping @Sendable (String) async -> Void = { _ in }
  ) {
    self.tor = tor
    self.bridges = bridges
    self.sockets = sockets
    self.pow = pow
    self.navia = navia
    self.deliveries = deliveries
    self.visibility = visibility
    self.registry = registry
    self.receipts = receipts
    self.payFunding = payFunding
    self.mediatorDID = mediatorDID
    self.clock = clock
    self.wallClock = wallClock
    self.randomUnit = randomUnit
    self.spreadLine = spreadLine ?? SpreadLine(clock: clock)
    self.log = log
    self.maximum = maximum
    self.closedRefusal = closedRefusal
    self.closedDestination = closedDestination
  }

  /// Tells `activity` of every frame and every send of every link, from now on.
  public func observe(_ activity: (any MailboxLinkActivity)?) {
    state.withLock { $0.activity = activity }
  }

  private func activity() -> (any MailboxLinkActivity)? { state.withLock { $0.activity } }

  // MARK: WhistleSession

  public func onSessionOpen() {
    let task = Task { [visibility] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          let starts = visibility.starts
          if visibility.isVisible() { await self.onForeground() }
          for await _ in starts { await self.onForeground() }
        }
        group.addTask { for await _ in visibility.stops { await self.onBackground() } }
      }
    }
    let old = state.withLock { state in
      state.sessionOpen = true
      let old = state.sessionTask
      state.sessionTask = task
      return old
    }
    old?.cancel()
    sessionOpens.send(())
  }

  public func onSessionClosed() async {
    let (ended, tasks) = state.withLock { state in
      state.sessionOpen = false
      let tasks = [state.sessionTask, state.torAsk]
      state.sessionTask = nil
      state.torAsk = nil
      let ended = Array(state.links.values)
      state.links.removeAll()
      let waiting = Array(state.callAuths.values) + Array(state.turns.values)
      state.callAuths.removeAll()
      state.turns.removeAll()
      state.lastTurn = nil
      state.owedAtTurn.removeAll()
      return (ended, tasks + waiting.map { Optional($0) })
    }
    for task in tasks { task?.cancel() }
    for link in ended { link.shutDown() }
    await releaseTor()
  }

  /// Gives back the mailboxes' hold on Tor, never the wake log's, and waits no longer than 5 s for
  /// it: Tor that is slow to end must not hold the lock.
  private func releaseTor() async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      let resumed = OSAllocatedUnfairLock(initialState: false)
      let finish: @Sendable () -> Void = {
        if !resumed.withLock({
          let was = $0
          $0 = true
          return was
        }) {
          done.resume()
        }
      }
      Task { [tor] in
        await tor.release(.mailboxes)
        finish()
      }
      Task {
        try? await Task.sleep(for: .seconds(5))
        finish()
      }
    }
  }

  private func onForeground() async {
    await tor.setDormant(false)
    let links = state.withLock { Array($0.links.values) }
    // Each link wakes on a moment of its own, so a phone with many mailboxes does not open them
    // all in one instant
    for link in links {
      Task { [clock, visibility] in
        try? await clock.sleep(for: Self.jitter(randomUnit()))
        if visibility.isVisible() { link.resume() }
      }
    }
  }

  /// 0 to 3 seconds.
  static func jitter(_ unit: Double) -> Duration {
    .milliseconds(Int64(min(max(unit, 0), 1) * 3_000))
  }

  private func onBackground() async {
    do {
      try await receipts.flushNow()
    } catch {
      return
    }
    let links = state.withLock { Array($0.links.values) }
    await withTaskGroup(of: Void.self) { group in
      for link in links { group.addTask { await link.awaitWrites() } }
    }
    if visibility.isVisible() { return }
    await withTaskGroup(of: Void.self) { group in
      for link in links {
        group.addTask { [clock, randomUnit, visibility, weak self] in
          try? await clock.sleep(for: Self.jitter(randomUnit()))
          // The link of a call that is engaged stays up: its `answer`, `ice` and `end` cross it
          if !visibility.isVisible(), self?.isHeldForCall(link.whistleDid) != true {
            link.suspendForBackground()
            // A call that took the link between the check and the suspend still holds it
            if self?.isHeldForCall(link.whistleDid) == true { link.resume() }
          }
        }
      }
    }
    await tor.setDormant(true)
  }

  /// Asks Tor to start, unless the app is in the background.
  private func askTor() {
    state.withLock { held in
      // A call holds its link in the background too, so Tor may start for it
      guard held.sessionOpen, visibility.isVisible() || !held.callHolds.isEmpty, held.torAsk == nil
      else { return }
      held.torAsk = Task { [weak self] in
        guard let self else { return }
        do {
          _ = try await tor.start(choice: bridges, hold: .mailboxes)
        } catch is CancellationError {
        } catch {
          log.debug("Tor could not be asked to start (\(errorTypeName(error)))")
        }
        state.withLock { $0.torAsk = nil }
      }
    }
  }

  // MARK: Tor, for the scheduler

  /// Whether Tor is up, so that a link can be dialled; it is asked to start when not.
  public func torReady() -> Bool {
    if tor.status == .ready { return true }
    askTor()
    return false
  }

  /// Returns once `torReady()`, or when cancelled.
  public func awaitTor() async {
    while !Task.isCancelled && !torReady() {
      let updates = tor.statusUpdates()
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          for await status in updates where status == .ready { return }
        }
        group.addTask { [clock] in
          try? await clock.sleep(for: AppConstants.Whistle.torStartRepeat)
        }
        await group.next()
        group.cancelAll()
      }
    }
  }

  /// Drops what asks for the link of `mailboxDid` to be dialled: what it owes stays queued for a
  /// later dial.
  public func giveUp(_ mailboxDid: String) {
    // Below Maximum a link goes on waiting and dials once Tor is back, as it did before
    guard maximum() else { return }
    state.withLock { $0.links[mailboxDid] }?.giveUp()
  }

  // MARK: Links

  private func linkFor(_ mailboxDid: String) -> WhistleLink {
    let (link, created) = state.withLock { state -> (WhistleLink, Bool) in
      if let existing = state.links[mailboxDid] { return (existing, false) }
      let link = WhistleLink(
        whistleDid: mailboxDid, kind: .mailbox, mediatorDID: mediatorDID, sockets: sockets,
        pow: pow, navia: navia, deliveries: deliveries,
        torStatus: { [tor] in tor.status }, torUpdates: { [tor] in tor.statusUpdates() },
        requestTor: { [weak self] in self?.askTor() },
        onAuthenticated: { [weak self] did in try await self?.onAuthenticated(did) },
        onDrained: { [weak self] link in self?.onDrained(link) },
        onClosedRefusal: { [closedRefusal] closing in
          Task { await closedRefusal.take(did: mailboxDid, closing: closing) }
        },
        onClosedDestination: closedDestination,
        clock: clock, wallClock: wallClock,
        restoreCount: { [registry] in try? await registry().restoreCount(of: mailboxDid) },
        onFrame: { [weak self] in self?.activity()?.frame(mailboxDid) },
        onQuiet: { [quieted] in quieted.send(QuietMailbox(did: mailboxDid, since: $0)) },
        spreads: maximum, spreadLine: spreadLine, randomUnit: randomUnit, log: log)
      state.links[mailboxDid] = link
      return (link, true)
    }
    if created, !visibility.isVisible(), !isHeldForCall(mailboxDid) {
      link.suspendForBackground()
      if isHeldForCall(mailboxDid) { link.resume() }
    }
    return link
  }

  private func onAuthenticated(_ mailboxDid: String) async throws {
    // The link's task may come from work that had a reach; the watch below must not inherit it
    try await MailboxReach.$current.withValue(nil) {
      authenticated.send(mailboxDid)
      keepCallAuth(mailboxDid)
      try await registry().onLinkUp(mailboxDid: mailboxDid)
    }
  }

  /// Sets the ring verifier of `mailboxDid` on the mediator (`call-auth`) as its chat stands, and
  /// again each time the chat turns callable, is blocked or is unblocked. It outlives the link: a
  /// block that comes while the link is down wakes it, because the mediator keeps the old
  /// verifier until it is told to clear it, and a ring from the blocked peer would still go
  /// through. The next authentication starts a new watch, which sends the chat as it stands then.
  /// The mediator keeps no verifier for a mailbox that has not sent one, so a mailbox with no
  /// callable chat is not callable.
  private func keepCallAuth(_ mailboxDid: String) {
    let task = Task { [weak self, registry] in
      for await peer in registry().callPeers(mailboxDid: mailboxDid) {
        if Task.isCancelled { return }
        guard let self else { return }
        if authenticatedLink(mailboxDid) != nil {
          await sendCallAuth(mailboxDid, peer: peer)
        } else if peer == nil, await hasRow(mailboxDid) {
          wake(mailboxDid)
        }
      }
    }
    state.withLock { $0.callAuths.updateValue(task, forKey: mailboxDid) }?.cancel()
  }

  private func sendCallAuth(_ mailboxDid: String, peer: String?) async {
    guard authenticatedLink(mailboxDid) != nil else { return }
    var verifier: Data?
    if let peer {
      do {
        verifier = try await navia.ringVerifier(ownDid: mailboxDid, peerDid: peer)
        // Navia closed: the mailbox stays as the mediator has it until the next link-up
        if verifier == nil { return }
      } catch {
        log.warning("Could not derive a call verifier (\(errorTypeName(error)))")
      }
    }
    let reply = try? await request(
      whistleDid: mailboxDid, type: MediatorPlaintext.typeCallAuth, requires: [.call],
      members: MediatorPlaintext.callAuthMembers(verifier: verifier), id: nil,
      timeout: AppConstants.Mediator.controlReplyTimeout)
    if case .nacked(let code, _)? = reply?.result {
      log.debug("The mediator refused a call-auth (\(code.rawValue))")
    }
  }

  private func onDrained(_ link: WhistleLink) {
    state.withLock { state in
      if state.links[link.whistleDid] === link { state.links.removeValue(forKey: link.whistleDid) }
    }
    sockets.release(whistleDid: link.whistleDid)
  }

  /// The session of any authenticated mailbox link, for what the account needs from the mediator
  /// when it has no main socket: the pay window and features.
  public func anyMediatorSession() -> MediatorSession? {
    state.withLock { Array($0.links.values) }.lazy.compactMap(\.mediatorSession).first
  }

  private func authenticatedLink(_ mailboxDid: String) -> WhistleLink? {
    state.withLock { $0.links[mailboxDid] }.flatMap { $0.isAuthenticated ? $0 : nil }
  }

  // MARK: The reach of the work that runs

  /// Below Maximum there is none: a frame on the main socket brings up a chat still on a mailbox,
  /// as it did before the level dropped.
  private var reach: MailboxReach? { maximum() ? MailboxReach.current : nil }

  private func allows(_ mailboxDid: String) -> Bool {
    !maximum() || MailboxReach.allows(mailboxDid)
  }

  // MARK: One act on several chats

  /// One act of the person on several chats at Maximum: each chat's mailbox after the first is
  /// written only once a gap of the catch-up has passed since the one before ran, so that they do
  /// not move together, not even after the app was suspended with turns waiting. `besideMain` when
  /// the act also writes a chat of the main account, whose frames leave at once: then the first
  /// mailbox waits its gap too. What a mailbox owes meanwhile stays queued. A chat the person
  /// opens or calls is not made to wait.
  public func spread(_ mailboxDids: [String], besideMain: Bool = false) {
    guard maximum() else { return }
    var seen = Set<String>()
    let chats = mailboxDids.filter { seen.insert($0).inserted }
    let shown = chats.filter { did in state.withLock { $0.links[did] }?.hasPin == true }
    let atOnce = besideMain ? shown.count : max(1, shown.count)
    for did in (shown + chats.filter { !shown.contains($0) }).dropFirst(atOnce) {
      let gap = AppConstants.Mailbox.catchUpGap(
        raw: -Double(AppConstants.Mailbox.catchUpGapMean.components.seconds) * 1_000
          * Foundation.log(1 - randomUnit()))
      state.withLock { state in
        guard state.sessionOpen, state.turns[did] == nil else { return }
        let before = state.lastTurn
        let turn = Task { [weak self, clock] in
          await before?.value
          guard !Task.isCancelled, (try? await clock.sleep(for: gap)) != nil,
            self?.state.withLock({ $0.turns.removeValue(forKey: did) != nil }) == true
          else { return }
          await self?.takeTurn(did)
        }
        state.turns[did] = turn
        state.lastTurn = turn
      }
    }
  }

  /// Whether the turn of `mailboxDid` is still to come; `owed` when what is held back would have
  /// brought its link up.
  private func holdsBack(_ mailboxDid: String, owed: Bool = false) -> Bool {
    state.withLock { state in
      guard state.turns[mailboxDid] != nil else { return false }
      if owed { state.owedAtTurn.insert(mailboxDid) }
      return true
    }
  }

  /// The person is at this chat now.
  private func endWait(_ mailboxDid: String) {
    guard let turn = state.withLock({ $0.turns.removeValue(forKey: mailboxDid) }) else { return }
    turn.cancel()
    Task { [weak self] in await self?.takeTurn(mailboxDid) }
  }

  /// Sends what the mailbox owes: on its link when that is up, otherwise by bringing it up, if
  /// anything held back would have.
  private func takeTurn(_ mailboxDid: String) async {
    let owed = state.withLock { $0.owedAtTurn.remove(mailboxDid) != nil }
    if isUp(mailboxDid) {
      do {
        try await onAuthenticated(mailboxDid)
      } catch {
        log.debug("The sends of a waiting mailbox ended (\(errorTypeName(error)))")
      }
    } else if owed, await hasRow(mailboxDid) {
      wake(mailboxDid)
    }
  }

  // MARK: WhistleControl

  public func authentications() -> AsyncStream<String> { authenticated.stream() }

  /// Each mailbox whose link closes because nothing more came on it, from now on.
  public func quiet() -> AsyncStream<QuietMailbox> { quieted.stream() }

  public func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    guard allows(whistleDid), !holdsBack(whistleDid, owed: reach == nil),
      let link = authenticatedLink(whistleDid)
    else {
      wake(whistleDid)
      return ControlReply(result: .notSent(.notConnected), connectionId: 0)
    }
    return try await link.request(
      type, requires: requires, members: members, id: id, timeout: timeout)
  }

  // MARK: The wire

  /// Whether `did` is a mailbox account, opening Navia first when `openNavia` and it is closed.
  ///
  /// - Throws: `NaviaClosedError` when Navia is closed and `openNavia` is false.
  public func carries(_ did: String, openNavia: Bool = false) async throws -> Bool {
    openNavia
      ? try await navia.isLinkDid(did, kind: .mailbox)
      : try await navia.isLinkDidIfOpen(did, kind: .mailbox)
  }

  public func isUp(_ mailboxDid: String) -> Bool {
    authenticatedLink(mailboxDid) != nil
  }

  public func openMailboxes() -> [String] {
    state.withLock { Array($0.links.values) }.filter(\.isAuthenticated).map(\.whistleDid)
  }

  /// Asks the link of `mailboxDid` to connect at once and pick up what is owed. Work the person
  /// did not ask for wakes nothing (`MailboxReach`).
  public func wake(_ mailboxDid: String) {
    wake(mailboxDid, forTurn: false)
  }

  private func wake(_ mailboxDid: String, forTurn: Bool) {
    guard reach == nil, !holdsBack(mailboxDid, owed: !forTurn), state.withLock({ $0.sessionOpen })
    else { return }
    askTor()
    let link = linkFor(mailboxDid)
    // On screen, and the return has not reached this link yet: what asks for it now is not lost
    if visibility.isVisible() { link.resume() }
    link.wake(forTurn: forTurn)
  }

  /// Whether `mailboxDid` may be dialled: it has a row that is not closed, or a close still owed. A
  /// DID with none, or one the mediator has confirmed closed, is never dialled, because the
  /// mediator would take the AUTH for a new mailbox that nothing here could ever close.
  public func hasRow(_ mailboxDid: String) async -> Bool {
    (try? await registry().dialableDids())?.contains(mailboxDid) == true
  }

  /// Wakes the link and waits for it to authenticate: true once it is up, false when `timeout` runs
  /// out first.
  public func awaitUp(_ mailboxDid: String, timeout: Duration) async -> Bool {
    await awaitUp(mailboxDid, timeout: timeout, forTurn: false)
  }

  /// `awaitUp(_:timeout:)` for a turn of the transfers: the dial it asks for is one `giveUp(_:)`
  /// drops, and none is asked for while the app is in the background.
  public func awaitUpForTurn(_ mailboxDid: String, timeout: Duration) async -> Bool {
    await awaitUp(mailboxDid, timeout: timeout, forTurn: true)
  }

  private func awaitUp(_ mailboxDid: String, timeout: Duration, forTurn: Bool) async -> Bool {
    guard allows(mailboxDid) else { return false }
    // Outside the timeout, which is for the link alone
    await state.withLock { $0.turns[mailboxDid] }?.value
    if isUp(mailboxDid) { return true }
    guard reach == nil else { return false }
    let opened = sessionOpens.stream()
    return await withTaskGroup(of: Bool.self) { group in
      group.addTask { [self] in
        if !state.withLock({ $0.sessionOpen }) { for await _ in opened { break } }
        guard !Task.isCancelled, await hasRow(mailboxDid) else { return false }
        wake(mailboxDid, forTurn: forTurn)
        for await value in linkFor(mailboxDid).stateUpdates() where value == .authenticated {
          return true
        }
        return false
      }
      group.addTask { [clock] in
        _ = try? await clock.sleep(for: timeout)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  /// Packs `envelope` from `mailboxDid` to `to` and sends it on the mailbox's own link, waiting for
  /// the mediator's answer. With the link not authenticated nothing is packed (the ratchet does not
  /// advance), the link is woken and the answer is `AckResult.notConnected`.
  ///
  /// - Throws: `RatchetNoSessionError` when the pair has no session yet; `NaviaClosedError` when
  ///   `openNavia` is false and Navia is closed; `ForeignMediatorError` when the recipient names
  ///   another mediator.
  public func send(mailboxDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> AckResult
  {
    try await send(
      mailboxDid: mailboxDid, to: to, envelope: envelope, openNavia: openNavia, mayPay: true)
  }

  private func send(
    mailboxDid: String, to: String, envelope: String, openNavia: Bool, mayPay: Bool
  ) async throws -> AckResult {
    // Work caused on another mailbox writes nothing here
    guard allows(mailboxDid),
      !holdsBack(mailboxDid, owed: !NoMailboxDial.active && reach == nil)
    else { return .notConnected }
    // A send nobody asked for brings no link up, and tells the scheduler of none that is down
    let mayDial = !NoMailboxDial.active && reach == nil
    let link = authenticatedLink(mailboxDid)
    if mayDial || link != nil { activity()?.sending(mailboxDid) }
    guard let link else {
      if mayDial, await hasRow(mailboxDid) { wake(mailboxDid) }
      return .notConnected
    }
    let packed =
      openNavia
      ? try await navia.packLinkRouted(envelope, from: mailboxDid, to: to, kind: .mailbox)
      : try await navia.packLinkRoutedIfOpen(envelope, from: mailboxDid, to: to, kind: .mailbox)
    let result = await link.send(packed, timeout: AppConstants.Whistle.sendConfirmTimeout)
    // A mark is paid for on the socket the NACK came on, which no lookup of a chat can change
    guard case .nacked(.paymentRequired, _) = result, let payFunding = payFunding() else {
      return result
    }
    guard mayPay else { return .unpaidAgain }
    let funded = await payFunding.fund(
      required: [PayMark(did: to, kind: .in)], optional: [PayMark(did: mailboxDid, kind: .in)],
      on: .mailbox(mailboxDid))
    switch funded {
    case .funded: break
    case .noToken: return result
    // With no word on the mark a later try may work: only an empty wallet is a missing subscription
    case .unavailable: return .nacked(code: .unavailable, retryAfterSeconds: nil)
    }
    return try await send(
      mailboxDid: mailboxDid, to: to, envelope: envelope, openNavia: openNavia, mayPay: false)
  }

  /// `send` without the wait for an answer: true when the frame was written. With the link down the
  /// frame is dropped and the link is not woken.
  public func sendUnconfirmed(mailboxDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> Bool
  {
    guard allows(mailboxDid), !holdsBack(mailboxDid),
      let link = authenticatedLink(mailboxDid)
    else {
      return false
    }
    let packed =
      openNavia
      ? try await navia.packLinkRouted(envelope, from: mailboxDid, to: to, kind: .mailbox)
      : try await navia.packLinkRoutedIfOpen(envelope, from: mailboxDid, to: to, kind: .mailbox)
    return await link.sendUnconfirmed(packed)
  }

  /// Sends `envelope` to `to` through the socket of `mailboxDid` and no other, bringing its link up
  /// first: the rebind of a contact, which must leave on the new mailbox and never on the main
  /// socket. Waits for the link up to `AppConstants.Whistle.closeWaitForLink`.
  ///
  /// - Throws: what `send` throws.
  public func sendVia(mailboxDid: String, to: String, envelope: String) async throws -> AckResult {
    guard await awaitUp(mailboxDid, timeout: AppConstants.Whistle.closeWaitForLink) else {
      return .notConnected
    }
    return try await send(mailboxDid: mailboxDid, to: to, envelope: envelope, openNavia: true)
  }

  public func bringUp(_ mailboxDid: String, timeout: Duration) async -> Bool {
    await awaitUp(mailboxDid, timeout: timeout)
  }

  /// Sends `envelope`, sealed in the session of `oldDid` and `to`, from the socket of `mailboxDid`:
  /// the rebind of a chat. Waits for the link up to `AppConstants.Whistle.closeWaitForLink`. With
  /// no session for the pair nothing leaves.
  public func sendRotation(mailboxDid: String, from oldDid: String, to: String, envelope: String)
    async throws -> AckResult
  {
    guard await awaitUp(mailboxDid, timeout: AppConstants.Whistle.closeWaitForLink),
      let link = authenticatedLink(mailboxDid)
    else { return .notConnected }
    let packed = try await navia.packLinkRotation(
      envelope, from: oldDid, via: mailboxDid, to: to)
    return await link.send(packed, timeout: AppConstants.Whistle.sendConfirmTimeout)
  }

  /// Tells the mediator that `mailboxDid` is over (`mailbox-close`), once its link is up, and gives
  /// the link up. An unanswered close leaves the mailbox to the mediator's sweep.
  @discardableResult
  public func close(_ mailboxDid: String) async -> Bool {
    var confirmed = false
    for _ in 0..<Self.closeAttempts {
      guard await awaitUp(mailboxDid, timeout: AppConstants.Whistle.closeWaitForLink) else {
        continue
      }
      let reply = try? await request(
        whistleDid: mailboxDid, type: Self.typeMailboxClose, requires: [], members: JSONObject(),
        timeout: AppConstants.Whistle.closeWaitForLink)
      // A refusal or a lost answer is asked again; only the mediator's word ends it
      switch reply?.result {
      case .acked?, .replied?: confirmed = true
      default: continue
      }
      break
    }
    retire(mailboxDid)
    return confirmed
  }

  static let closeAttempts = 3

  public func abandon(_ mailboxDid: String) async {
    if isUp(mailboxDid) {
      _ = try? await request(
        whistleDid: mailboxDid, type: Self.typeMailboxClose, requires: [], members: JSONObject(),
        timeout: AppConstants.Whistle.closeWaitForLink)
    }
    retire(mailboxDid)
  }

  static let typeMailboxClose = "https://didcomm.org/navia/1.0/mailbox-close"

  /// The mailbox is over: no new dial, and once the link has written its last ACK its Tor port is
  /// given back and the link is forgotten.
  public func retire(_ mailboxDid: String) {
    state.withLock { $0.callAuths.removeValue(forKey: mailboxDid) }?.cancel()
    state.withLock { $0.links[mailboxDid] }?.retire()
  }

  /// Keeps the link of `mailboxDid` open, dialling at once, until `unpin`. Calls nest.
  public func pin(_ mailboxDid: String) {
    guard state.withLock({ $0.sessionOpen }) else { return }
    endWait(mailboxDid)
    askTor()
    linkFor(mailboxDid).pin()
  }

  public func unpin(_ mailboxDid: String) {
    state.withLock { $0.links[mailboxDid] }?.unpin()
  }

  /// A call is engaged on `mailboxDid`: its link is pinned and is not suspended in the background,
  /// until the matching `releaseForCall`. Calls nest.
  public func holdForCall(_ mailboxDid: String) {
    // A closed session has no link to hold; counting the hold would make the release take away a pin of someone else's
    let counted = state.withLock { state -> Bool in
      guard state.sessionOpen else { return false }
      state.callHolds[mailboxDid, default: 0] += 1
      return true
    }
    guard counted else { return }
    endWait(mailboxDid)
    askTor()
    let link = linkFor(mailboxDid)
    link.resume()
    link.pin()
  }

  /// The call on `mailboxDid` is over, its `end` and TURN release sent.
  public func releaseForCall(_ mailboxDid: String) {
    let held = state.withLock { state -> Bool in
      guard let count = state.callHolds[mailboxDid] else { return false }
      state.callHolds[mailboxDid] = count > 1 ? count - 1 : nil
      return true
    }
    guard held else { return }
    unpin(mailboxDid)
    // A call that ends in the background leaves its link awake: it sleeps again like the others
    if !visibility.isVisible(), !isHeldForCall(mailboxDid) {
      state.withLock { $0.links[mailboxDid] }?.suspendForBackground()
    }
  }

  /// Whether a call is engaged on `mailboxDid` (`holdForCall`).
  public func isHeldForCall(_ mailboxDid: String) -> Bool {
    state.withLock { $0.callHolds[mailboxDid] != nil }
  }

  /// Closes the socket of `mailboxDid` and forgets what asked for it, keeping a pin: the link dials
  /// again only for a new reason.
  public func hangUp(_ mailboxDid: String) {
    guard let link = state.withLock({ $0.links[mailboxDid] }) else { return }
    link.suspendForBackground()
    link.resume()
  }

  /// The state of the link of `mailboxDid`, and each change of it.
  public func state(of mailboxDid: String) -> AsyncStream<WhistleLinkState> {
    linkFor(mailboxDid).stateUpdates()
  }
}
