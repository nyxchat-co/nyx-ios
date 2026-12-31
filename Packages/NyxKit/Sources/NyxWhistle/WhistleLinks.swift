import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxOnion
import NyxProtocol
import NyxTor
import os

/// Whether the app is on screen, and each time it comes or goes: the whistle links follow it, and
/// nothing of a whistle runs in the background.
public protocol WhistleVisibility: Sendable {
  func isVisible() -> Bool

  /// Yields on each return to the foreground while iterated.
  var starts: AsyncStream<Void> { get }

  /// Yields each time the app leaves the foreground while iterated.
  var stops: AsyncStream<Void> { get }
}

/// What the links need of Tor: its status and the holds that keep it running.
public protocol WhistleTor: Sendable {
  var status: TorStatus { get }
  func statusUpdates() -> AsyncStream<TorStatus>
  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  func setDormant(_ dormant: Bool) async
  func stop() async
  /// Lets go of `hold`; Tor ends only when no other hold, the wake log's included, is left.
  func release(_ hold: TorHold) async
}

extension TorController: WhistleTor {}

/// The owner of the whistle links (`docs/protocols/whistles.md`, "Transport: one socket over Tor
/// per whistle"): one `WhistleLink` per whistle account, made when something first asks for it. It
/// is the whistle side of the app's network: it is `WhistleWire` for the data layer and
/// `WhistleTransport` for the screens, and it holds no reference to the main socket, its
/// repository, its control client, the advertise writer or the app's shared HTTP client. Its only
/// way out is the `WhistleSocketFactory`.
///
/// Lifecycle. The links live with the session: `onSessionOpen()` starts watching the app's
/// visibility and `onSessionClosed()` (lock, logout) retires every origin, closes every socket and
/// stops Tor. On each return to the foreground, Tor is told to wake whether or not the user has
/// whistles; when the user has whistles that are not closed, Tor is asked to start (holding
/// `TorHold.whistles`) and each link polls once, in random order: the first after a random
/// `AppConstants.Whistle.pollFirstRange`, each next one a random `pollGapRange` after the one
/// before. With no whistle, Tor is never started here. In the background the links close and Tor
/// sleeps, once the `delivered` receipts held for them have been written. There is no push and no
/// background work for a whistle.
///
/// Sends never wait on their caller. A send into a link that is not authenticated packs nothing,
/// wakes the link and answers `AckResult.notConnected`; the row stays queued and the link, once
/// authenticated, hands the owed work to `WhistleRepository.onLinkUp(whistleDid:)`. An unconfirmed
/// send is not owed work: into a link that is down it is dropped and wakes nothing.
public final class WhistleLinks: WhistleWire, WhistleControl, WhistleTransport, WhistleSession,
  Sendable
{
  private let tor: any WhistleTor
  private let bridges: @Sendable () async throws -> TorBridgeChoice
  private let sockets: any WhistleSocketFactory
  private let pow: any PowSolver
  private let navia: any WhistleNavia
  private let deliveries: any InboundDeliveries
  private let visibility: any WhistleVisibility
  private let whistles: @Sendable () -> any WhistleRepository
  private let receipts: any DeliveredReceiptQueue
  private let mediatorDID: String
  private let clock: any Clock<Duration>
  private let wallClock: any NyxClock
  private let randomUnit: @Sendable () -> Double
  /// Where the links that waited for Tor together take their gaps.
  private let spreadLine: SpreadLine
  private let log: NyxLog

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let authenticated = EventBroadcast<String>()

  private struct State {
    var links: [String: WhistleLink] = [:]
    var sessionOpen = false
    var sessionTask: Task<Void, Never>?
    var pollTask: Task<Void, Never>?
    var torAsk: Task<Void, Never>?
  }

  /// The links of the app's session over Tor.
  public convenience init(
    tor: any WhistleTor,
    bridges: @escaping @Sendable () async throws -> TorBridgeChoice,
    sockets: any WhistleSocketFactory,
    navia: NaviaManager,
    deliveries: any InboundDeliveries,
    visibility: any WhistleVisibility,
    whistles: @escaping @Sendable () -> any WhistleRepository,
    receipts: any DeliveredReceiptQueue,
    mediatorDID: String,
    spreadLine: SpreadLine
  ) {
    self.init(
      tor: tor, bridges: bridges, sockets: sockets, pow: UniffiPowSolver(), navia: navia,
      deliveries: deliveries, visibility: visibility, whistles: whistles, receipts: receipts,
      mediatorDID: mediatorDID, clock: ContinuousClock(), wallClock: SystemClock(),
      randomUnit: { Double.random(in: 0...1) }, log: NyxLog(.whistles), spreadLine: spreadLine)
  }

  init(
    tor: any WhistleTor,
    bridges: @escaping @Sendable () async throws -> TorBridgeChoice,
    sockets: any WhistleSocketFactory,
    pow: any PowSolver,
    navia: any WhistleNavia,
    deliveries: any InboundDeliveries,
    visibility: any WhistleVisibility,
    whistles: @escaping @Sendable () -> any WhistleRepository,
    receipts: any DeliveredReceiptQueue,
    mediatorDID: String,
    clock: any Clock<Duration>,
    wallClock: any NyxClock,
    randomUnit: @escaping @Sendable () -> Double,
    log: NyxLog,
    spreadLine: SpreadLine? = nil
  ) {
    self.spreadLine = spreadLine ?? SpreadLine(clock: clock)
    self.tor = tor
    self.bridges = bridges
    self.sockets = sockets
    self.pow = pow
    self.navia = navia
    self.deliveries = deliveries
    self.visibility = visibility
    self.whistles = whistles
    self.receipts = receipts
    self.mediatorDID = mediatorDID
    self.clock = clock
    self.wallClock = wallClock
    self.randomUnit = randomUnit
    self.log = log
  }

  // MARK: WhistleSession

  /// Starts following the app's visibility. Called once the session's handlers are registered.
  public func onSessionOpen() {
    // The task holds the manager until the session ends: `onSessionClosed` cancels it
    let task = Task { [visibility] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          let starts = visibility.starts
          // A session opened with the app on screen has no start to wait for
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
  }

  /// Ends the links with the session: every origin is retired first (so a frame still in the
  /// pipeline gets no handler and no ACK), the sockets close, and Tor stops. Returns once Tor has
  /// stopped. Called before the message handlers are removed.
  public func onSessionClosed() async {
    let (ended, tasks) = state.withLock { state in
      state.sessionOpen = false
      let tasks = [state.sessionTask, state.pollTask, state.torAsk]
      state.sessionTask = nil
      state.pollTask = nil
      state.torAsk = nil
      let ended = Array(state.links.values)
      state.links.removeAll()
      return (ended, tasks)
    }
    for task in tasks { task?.cancel() }
    for link in ended { link.shutDown() }
    await tor.stop()
  }

  private func onForeground() async {
    // The flag follows the app's visibility, whistles or not: a client started later (the Tor
    // settings, the directory) must not inherit a sleep from an earlier background
    await tor.setDormant(false)
    let linked: [LinkedWhistle]
    do {
      linked = try await whistles().linkedWhistles()
    } catch {
      log.warning("The whistles could not be listed (\(errorTypeName(error)))")
      return
    }
    if linked.isEmpty { return }
    askTor()
    // The links stopped by the background dial again for what they hold a reason for: a thread on
    // screen reconnects at once. Every other link polls once, in random order
    var ordered = linked
    var generator = SeededUnit(unit: randomUnit)
    ordered.shuffle(using: &generator)
    let existing = state.withLock { state in
      state.pollTask?.cancel()
      return Array(state.links.values)
    }
    for link in existing { link.resume() }
    let poll = Task { [weak self] in
      for (index, entry) in ordered.enumerated() {
        guard let self else { return }
        let range =
          index == 0 ? AppConstants.Whistle.pollFirstRange : AppConstants.Whistle.pollGapRange
        let wait = range.lowerBound + (range.upperBound - range.lowerBound) * randomUnit()
        do {
          try await clock.sleep(for: wait)
        } catch {
          return
        }
        linkFor(entry.whistleDid).poll()
      }
    }
    state.withLock { $0.pollTask = poll }
    for entry in ordered {
      if let link = state.withLock({ $0.links[entry.whistleDid] }), link.hasPin { link.wake() }
    }
  }

  private func onBackground() async {
    state.withLock { $0.pollTask }?.cancel()
    // A whistle's receipt is written on its link, which drops it once stopped: the links wait for
    // the queue's flush, which gives up after 3 s, and for the sockets to take what it wrote
    do {
      try await receipts.flushNow()
    } catch {
      return
    }
    let links = state.withLock { Array($0.links.values) }
    await withTaskGroup(of: Void.self) { group in
      for link in links { group.addTask { await link.awaitWrites() } }
    }
    // The app came back while the receipts went out: its foreground has run and wants these links
    if visibility.isVisible() { return }
    for link in links { link.suspendForBackground() }
    await tor.setDormant(true)
  }

  /// Asks Tor to start, unless the app is in the background, where nothing of a whistle runs.
  private func askTor() {
    state.withLock { held in
      guard held.sessionOpen, visibility.isVisible(), held.torAsk == nil else { return }
      held.torAsk = Task { [weak self] in
        guard let self else { return }
        // The whistles' own hold, kept until the session ends: the Tor screen's release never
        // stops what a whistle needs
        do {
          _ = try await tor.start(choice: bridges, hold: .whistles)
        } catch is CancellationError {
        } catch {
          log.warning("Tor could not be asked to start (\(errorTypeName(error)))")
        }
        state.withLock { $0.torAsk = nil }
      }
    }
  }

  // MARK: Links

  private func linkFor(_ whistleDid: String) -> WhistleLink {
    let (link, created) = state.withLock { state -> (WhistleLink, Bool) in
      if let existing = state.links[whistleDid] { return (existing, false) }
      let link = WhistleLink(
        whistleDid: whistleDid, kind: .whistle, mediatorDID: mediatorDID, sockets: sockets,
        pow: pow,
        navia: navia, deliveries: deliveries,
        torStatus: { [tor] in tor.status }, torUpdates: { [tor] in tor.statusUpdates() },
        requestTor: { [weak self] in self?.askTor() },
        onAuthenticated: { [weak self] did in try await self?.onAuthenticated(did) },
        onDrained: { [weak self] link in self?.onDrained(link) },
        clock: clock, wallClock: wallClock,
        // A whistle account is apart from the others at every level, so its link spreads always
        spreads: { true }, spreadLine: spreadLine, randomUnit: randomUnit,
        log: log)
      state.links[whistleDid] = link
      return (link, true)
    }
    // A link made while the app is in the background keeps what it is asked for until the
    // foreground
    if created, !visibility.isVisible() { link.suspendForBackground() }
    return link
  }

  private func onAuthenticated(_ whistleDid: String) async throws {
    authenticated.send(whistleDid)
    // The control outbox is the main account's and is never flushed here: whistle threads have no
    // row in it, and a flush at this instant would tie the main socket's sends to a whistle's AUTH
    try await whistles().onLinkUp(whistleDid: whistleDid)
  }

  private func onDrained(_ link: WhistleLink) {
    state.withLock { state in
      if state.links[link.whistleDid] === link { state.links.removeValue(forKey: link.whistleDid) }
    }
    sockets.release(whistleDid: link.whistleDid)
  }

  private func authenticatedLink(_ whistleDid: String) -> WhistleLink? {
    state.withLock { $0.links[whistleDid] }.flatMap { $0.isAuthenticated ? $0 : nil }
  }

  private func linked() async throws -> [LinkedWhistle] {
    try await whistles().linkedWhistles()
  }

  // MARK: WhistleControl

  public func authentications() -> AsyncStream<String> { authenticated.stream() }

  public func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    guard let link = authenticatedLink(whistleDid) else {
      wake(whistleDid)
      return ControlReply(result: .notSent(.notConnected), connectionId: 0)
    }
    return try await link.request(
      type, requires: requires, members: members, id: id, timeout: timeout)
  }

  // MARK: WhistleWire

  public func carries(_ did: String) async throws -> Bool {
    try await navia.isLinkDidIfOpen(did, kind: .whistle)
  }

  public func isUp(_ whistleDid: String) -> Bool {
    authenticatedLink(whistleDid) != nil
  }

  public func wake(_ whistleDid: String) {
    guard state.withLock({ $0.sessionOpen }) else { return }
    askTor()
    resumed(linkFor(whistleDid)).wake()
  }

  /// On screen, and the return has not reached `link` yet: what asks for it now is not lost.
  private func resumed(_ link: WhistleLink) -> WhistleLink {
    if visibility.isVisible() { link.resume() }
    return link
  }

  /// Drops what asks for the link of `whistleDid` to be dialled: what it owes stays queued for a
  /// later dial. Only what a turn asked for is dropped (`awaitUpForTurn(_:timeout:)`).
  public func giveUp(_ whistleDid: String) {
    state.withLock { $0.links[whistleDid] }?.giveUp()
  }

  public func awaitUp(_ whistleDid: String, timeout: Duration) async -> Bool {
    await awaitUp(whistleDid, timeout: timeout, forTurn: false)
  }

  /// `awaitUp(_:timeout:)` for a turn of the transfers: the dial it asks for is one `giveUp(_:)`
  /// drops, and none is asked for while the app is in the background.
  public func awaitUpForTurn(_ whistleDid: String, timeout: Duration) async -> Bool {
    await awaitUp(whistleDid, timeout: timeout, forTurn: true)
  }

  private func awaitUp(_ whistleDid: String, timeout: Duration, forTurn: Bool) async -> Bool {
    if isUp(whistleDid) { return true }
    guard state.withLock({ $0.sessionOpen }) else { return false }
    askTor()
    let link = resumed(linkFor(whistleDid))
    link.wake(forTurn: forTurn)
    return await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await value in link.stateUpdates() where value == .authenticated { return true }
        return false
      }
      group.addTask { [clock] in
        // A cancelled sleep ends the task at once, and the first answer decides
        _ = try? await clock.sleep(for: timeout)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  public func send(whistleDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> AckResult
  {
    guard let link = authenticatedLink(whistleDid) else {
      wake(whistleDid)
      return .notConnected
    }
    let packed =
      openNavia
      ? try await navia.packLinkRouted(envelope, from: whistleDid, to: to, kind: .whistle)
      : try await navia.packLinkRoutedIfOpen(
        envelope, from: whistleDid, to: to, kind: .whistle)
    return await link.send(packed, timeout: AppConstants.Whistle.sendConfirmTimeout)
  }

  public func sendUnconfirmed(whistleDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> Bool
  {
    // The frame is dropped when the link is down, so it leaves no demand behind for a dial
    guard let link = authenticatedLink(whistleDid) else { return false }
    let packed =
      openNavia
      ? try await navia.packLinkRouted(envelope, from: whistleDid, to: to, kind: .whistle)
      : try await navia.packLinkRoutedIfOpen(
        envelope, from: whistleDid, to: to, kind: .whistle)
    return await link.sendUnconfirmed(packed)
  }

  public func retire(_ whistleDid: String) {
    state.withLock { $0.links[whistleDid] }?.retire()
  }

  public func holdFor(_ whistleDid: String, duration: Duration) {
    guard state.withLock({ $0.sessionOpen }) else { return }
    linkFor(whistleDid).holdFor(duration)
  }

  public func wakeAfter(_ whistleDid: String, delay: Duration) {
    Task { [weak self] in
      guard let self else { return }
      if delay > .zero { try? await clock.sleep(for: delay) }
      if isUp(whistleDid) {
        do {
          try await whistles().onLinkUp(whistleDid: whistleDid)
        } catch is CancellationError {
        } catch {
          log.warning("A whistle link could not send what it owed (\(errorTypeName(error)))")
        }
      } else {
        wake(whistleDid)
      }
    }
  }

  // MARK: WhistleTransport

  public func state(of conversationId: String) -> AsyncStream<WhistleLinkState> {
    let (stream, continuation) = AsyncStream.makeStream(of: WhistleLinkState.self)
    let task = Task { [weak self] in
      guard let self, let did = await whistleDid(of: conversationId) else {
        continuation.yield(.idle)
        continuation.finish()
        return
      }
      for await value in linkFor(did).stateUpdates() { continuation.yield(value) }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  public func pin(_ conversationId: String) {
    Task { [weak self] in
      guard let self, let did = await whistleDid(of: conversationId),
        state.withLock({ $0.sessionOpen })
      else { return }
      askTor()
      linkFor(did).pin()
    }
  }

  public func unpin(_ conversationId: String) {
    Task { [weak self] in
      guard let self, let did = await whistleDid(of: conversationId) else { return }
      state.withLock { $0.links[did] }?.unpin()
    }
  }

  public func warmUp() {
    askTor()
  }

  private func whistleDid(of conversationId: String) async -> String? {
    do {
      return try await linked().first { $0.conversationId == conversationId }?.whistleDid
    } catch {
      return nil
    }
  }
}

/// A random number generator over a closure of unit-interval doubles, so a test's shuffle is
/// scripted.
private struct SeededUnit: RandomNumberGenerator {
  let unit: @Sendable () -> Double

  mutating func next() -> UInt64 {
    UInt64(max(0, min(1, unit())) * Double(UInt64.max))
  }
}
