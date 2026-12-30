import CryptoKit
import Foundation
import NyxFoundation
import NyxNavia
import NyxOnion
import NyxProtocol
import os

/// The one owner of the Tor client for anonymous whistles.
///
/// Nothing runs until a caller asks. The three cases that may ask are a whistle that is not closed
/// with the app in the foreground, the Whistles directory or the new-whistle flow, and Advanced >
/// Tor; the callers are the whistle link and the screens, not this class. Making the controller
/// starts no client, creates no file and makes no native call.
///
/// Lifecycle, one at a time (`start`, `stop` and `wipe` share a lock, so a call that arrives while
/// another is suspended waits for it):
/// - `start` takes the person's bridge choice (`TorBridgeChoice`), picks the route itself, runs the
///   pluggable transport that route needs, starts navia-tor with the baked onion hosts and returns
///   while the client bootstraps; `status` follows it.
/// - The route is the controller's. It starts direct, judges a route blocked from the engine's
///   status and the time that counted (`TorRouteWatch`), moves down the ladder (`TorRoutePolicy`:
///   direct, then Snowflake or the person's webtunnel lines) and goes back to direct only when the
///   default network changes or the app starts cold. A move keeps every hold and publishes no
///   `off`. `route` says which route runs. It makes no request of its own: its inputs are the
///   status, the default-network callback (`TorNetwork`), the dormant flag and a clock.
/// - `setDormant` puts a running client to sleep in the background and wakes it on resume. The
///   flag is kept for a client that starts later, so a client started while the app is in the
///   background sleeps, and one started after a resume that found no client does not.
/// - `start` on a running client with the same choice is the foreground check, and never changes
///   the route. iOS can reclaim the
///   loopback sockets of a suspended app, which Android does not do to a process: go-pt marks a
///   transport whose listener died as failed, and navia-tor's accept loop keeps retrying on a dead
///   socket, so its port still looks open. `start` finds a failed transport, or an open port that
///   refuses a connection, and then stops the session and starts it again on the same route (new
///   ports, a new generation, so every `TorPort` of the old session stops being current). A caller
///   calls `start` with its choice on every return to the foreground, after `setDormant(false)`.
/// - `hold` and `release` say who still wants a client that runs: a caller holds as it starts,
///   and the release of the last hold stops the client, so a start made only for a screen does not
///   outlive it. `stop` and `wipe` drop every hold.
/// - `stop` ends the session and keeps the state on disk, so the next start is warm.
/// - `wipe` ends the session and deletes the state and cache directories (the last whistle is
///   deleted, the user resets Tor, the device is wiped). It also works in a process that never
///   started Tor.
///
/// Ports for `TorHttp` come from `openPort`: one isolated loopback SOCKS5 port per key, which
/// allows only the baked onion hosts on port 80 (navia-tor's rule), so neither this code nor any
/// other app on the phone can leave for the clearnet through it. A caller's key is any text, a
/// whistle DID included; the native client gets `nativeIsolationKey` of it (its keys are at most
/// 256 bytes, and a DID never crosses into native code or its logs). A port stays open until
/// `closePort` of the same key, and the client allows 64 at once, so the owner of a key closes it.
/// Every port wants a login (RFC 1929): the username is the key the native client sees, the
/// password is its session secret. `socksLogin` reads the secret at the moment it is asked for; the
/// controller never keeps it, so it ends with the session and is another one after a restart.
///
/// Failure and cancellation: a `start` that fails or is cancelled leaves nothing running (no
/// transport, no listener, status `failed` or `off`); `stop` and `wipe` finish once begun,
/// whatever cancels their caller. A call into the native library that has begun runs to its end,
/// because UniFFI's async calls ignore cancellation (`docs/parity.md`, Tor).
public actor TorController: TorPorts {
  private static let codeNoOnionHosts = "no_onion_hosts"
  private static let codeStateDirectory = "state_io"

  private let engine: any TorEngine
  private let transports: any BridgeTransports
  private let directories: TorDirectories
  private let fileManager: FileManager
  private let onionHosts: OnionHosts
  private let portProbe: any PortProbe
  private let log: NyxLog

  /// Serialises `start`, `stop` and `wipe` across their suspensions.
  private let lifecycle = AsyncLock()
  private let hub = TorStatusHub()

  /// The generation of the session that runs, or 0, for the callers that read it off the actor
  /// (`isCurrent`, `closePort`). Written with `session`.
  private let runningGeneration = OSAllocatedUnfairLock(initialState: UInt64(0))

  /// The port of each open native isolation key, for the foreground check. Written by `openPort`
  /// and `closePort`, and emptied when the session ends.
  private let openPorts = OSAllocatedUnfairLock(initialState: [String: UInt16]())

  /// Who wants the client to run: a `release` stops it only when this is empty.
  private var holds = Set<TorHold>()

  private var session: Session?
  private var nextGeneration: UInt64 = 0
  private var dormant = false
  /// The passes that keep a sleeping client awake (`holdAwake`): a count, so one that ends cannot
  /// put the client to sleep under another, or under the app that came to the foreground.
  private var awakePasses = 0
  /// Whether this process has started a session that tried direct: the cold start is the first.
  private var directProbed = false
  /// Whether the phone has a default network, as the session's network task last heard.
  private var online = true
  private var ticker: Task<Void, Never>?
  /// What a round that ended without a running client hands to the next start: its patience and
  /// whether every route failed. Cleared by a stop, a wipe and a client that works.
  private var carried: (patience: Int, unreachable: Bool)?
  private var watchers: [Task<Void, Never>] = []

  private let memory: any TorBridgeMemoryStore
  private let network: any TorNetwork
  /// Whether the person has picked a privacy level: until then Tor starts for nobody.
  private let levelChosen: @Sendable () -> Bool
  private let sleep: @Sendable (Duration) async throws -> Void
  private let now: @Sendable () -> Int64
  private let routeHub = TorRouteHub()

  /// A controller over `engine` and `transports`, with the client's files in `directories`.
  init(
    engine: any TorEngine, transports: any BridgeTransports, directories: TorDirectories,
    onionHosts: OnionHosts, portProbe: any PortProbe = LoopbackPortProbe(),
    fileManager: FileManager = .default, log: NyxLog = NyxLog(.tor),
    memory: any TorBridgeMemoryStore = NoTorBridgeMemory(),
    network: any TorNetwork = StaticTorNetwork(),
    levelChosen: @escaping @Sendable () -> Bool = { true },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.engine = engine
    self.transports = transports
    self.directories = directories
    self.onionHosts = onionHosts
    self.portProbe = portProbe
    self.fileManager = fileManager
    self.log = log
    self.memory = memory
    self.network = network
    self.levelChosen = levelChosen
    self.sleep = sleep
    self.now = now
  }

  /// The app's controller: navia-tor and go-pt behind it, the client's files in
  /// `applicationSupport/tor`, and the onion hosts this build carries.
  public static func live(
    applicationSupport: URL, onionHosts: OnionHosts, memory: any TorBridgeMemoryStore,
    network: any TorNetwork = PathTorNetwork(), levelChosen: @escaping @Sendable () -> Bool
  ) -> TorController {
    TorController(
      engine: UniffiTorEngine(), transports: NaviaPTBridgeTransports(),
      directories: .under(applicationSupport), onionHosts: onionHosts, memory: memory,
      network: network, levelChosen: levelChosen)
  }

  /// Where the client is. `off` until the first `start`.
  public nonisolated var status: TorStatus { hub.current }

  /// The status now, then every change. A reader that falls behind sees the newest.
  public nonisolated func statusUpdates() -> AsyncStream<TorStatus> { hub.updates() }

  /// The route that runs, now and on every change: which transport, whether Nyx chose it on its
  /// own, whether the phone is offline, whether every route has failed.
  public nonisolated var route: TorRoute { routeHub.current }

  public nonisolated func routeUpdates() -> AsyncStream<TorRoute> { routeHub.updates() }

  /// Yields each time the default network is now another one, while it is read. It starts
  /// watching the network, and no client.
  public nonisolated func networkChanges() -> AsyncStream<Void> {
    let events = network.events()
    return AsyncStream { continuation in
      let forwarding = Task {
        for await event in events where event == .changed { continuation.yield() }
        continuation.finish()
      }
      continuation.onTermination = { _ in forwarding.cancel() }
    }
  }

  /// Starts the client for the choice `choice` reads, or does nothing when it already runs and its
  /// transports and open ports still answer: the route of a running client is never touched by a
  /// start. A running client whose transport has failed or whose open port refuses a connection is
  /// stopped and started again on the same route; one that runs for another choice is kept when
  /// Returns the status as it stands: the bootstrap goes on in the background, so `ready` comes
  /// through `status`.
  ///
  /// The caller's `hold` is taken under the lifecycle lock, so a `stop` or `wipe` cannot fall
  /// between the hold and the start.
  ///
  /// A wake pass runs with the Keychain closed and a wake log with entries proves a choice was
  /// made, so it starts without asking; any other caller waits for the person's first choice.
  ///
  /// - Throws: `TorLevelNotChosenError` when no privacy level is chosen, and `CancellationError`
  ///   when the caller is cancelled while it waits or while the client starts; nothing is left
  ///   running then.
  @discardableResult
  public func start(
    choice: @Sendable () async throws -> TorBridgeChoice = { TorBridgeChoice() },
    hold: TorHold? = nil
  ) async throws -> TorStatus {
    guard hold == .wake || levelChosen() else { throw TorLevelNotChosenError() }
    return try await lifecycle.withLock {
      if let hold { holds.insert(hold) }
      if let running = session {
        // Only `reroute` changes the choice of a running session
        if await isIntact(running) { return hub.current }
        try await relaunch(Plan(of: running))
        return hub.current
      }
      if onionHosts.isEmpty { return fail(Self.codeNoOnionHosts) }
      // Read here, under the lock: lines saved a moment before were saved while nothing ran, so
      // `reroute` did nothing and only this launch can pick them up
      try await launch(freshPlan(try await choice()))
      return hub.current
    }
  }

  /// The person changed the bridge choice. A client on a route the new choice allows keeps it
  /// (direct, or exactly the bridge the choice names); any other
  /// starts again from the top of the new ladder. Nothing runs: nothing happens.
  public func reroute(_ choice: TorBridgeChoice) async throws {
    try await lifecycle.withLock {
      guard let running = session, running.choice != choice else { return }
      try await adopt(choice, running)
    }
  }

  /// Records that `hold` wants Tor to run, from now until `release` of it, `stop` or `wipe`. A
  /// caller that starts Tor passes its hold to `start` instead; this one is for a hold without a
  /// start.
  public func hold(_ hold: TorHold) {
    holds.insert(hold)
  }

  /// Ends `hold`. The client stops when that was the last hold, and goes on while another holds
  /// it. A hold that was not held changes nothing.
  public func release(_ hold: TorHold) async {
    guard holds.remove(hold) != nil, holds.isEmpty else { return }
    await Task { await self.shutDownExclusively(wipe: false) }.value
  }

  /// Ends the session and keeps its state on disk, and drops every hold. A no-op when nothing
  /// runs.
  public func stop() async {
    holds.removeAll()
    await Task { await self.shutDownExclusively(wipe: false) }.value
  }

  /// Ends the session and deletes the Tor state and cache. Safe in a process that never started
  /// Tor; idempotent. When the native wipe fails, the directories are deleted here instead.
  public func wipe() async {
    holds.removeAll()
    await Task { await self.shutDownExclusively(wipe: true) }.value
  }

  /// Sleeps a running client in the background and wakes it on resume. Remembered for the next
  /// `start`.
  public func setDormant(_ dormant: Bool) {
    self.dormant = dormant
    applyDormancy()
    // Only the app's own wake runs the move a network change left: a wake pass is short
    if !dormant, let running = session, running.networkChangedWhileAsleep {
      Task { await self.relaunchForNetwork(generation: running.generation) }
    }
  }

  /// Wakes the client for a pass whatever the background asked, until the matching `releaseAwake`.
  public func holdAwake() {
    awakePasses += 1
    applyDormancy()
  }

  public func releaseAwake() {
    awakePasses = max(0, awakePasses - 1)
    applyDormancy()
  }

  private var asleep: Bool { dormant && awakePasses == 0 }

  private func applyDormancy() {
    guard session != nil else { return }
    do {
      try engine.setDormant(asleep)
    } catch {
      log.warning("Dormant not applied: \(codeOf(error))")
    }
    resumeTicker()
  }

  public func openPort(isolationKey: String) async throws -> TorPort {
    guard let current = session else { throw TorNotRunningError() }
    guard !AndroidText.isBlank(isolationKey) else { throw TorIsolationKeyError() }
    let nativeKey = nativeIsolationKey(isolationKey)
    let number = try await engine.openPort(isolationKey: nativeKey)
    // The session can end while the port opens; a port of an ended one would dial nothing real
    guard session?.generation == current.generation else { throw TorNotRunningError() }
    openPorts.withLock { $0[nativeKey] = number }
    return TorPort(number: number, generation: current.generation, username: nativeKey)
  }

  public nonisolated func closePort(isolationKey: String) {
    guard runningGeneration.withLock({ $0 }) != 0 else { return }
    let nativeKey = nativeIsolationKey(isolationKey)
    openPorts.withLock { _ = $0.removeValue(forKey: nativeKey) }
    do {
      try engine.closePort(isolationKey: nativeKey)
    } catch {
      log.warning("Port not closed: \(codeOf(error))")
    }
  }

  public nonisolated func isCurrent(_ port: TorPort) -> Bool {
    runningGeneration.withLock { $0 } == port.generation
  }

  public nonisolated func socksLogin(_ port: TorPort) throws -> TorSocksLogin {
    guard isCurrent(port) else { throw TorNotRunningError() }
    return TorSocksLogin(username: port.username, password: try engine.proxySecret())
  }

  // MARK: - Start

  /// Whether the transports `running` started still run and the ports it opened still accept
  /// connections. The status is not read: a client that is bootstrapping or stalled is Arti's to
  /// mend, and only a dead socket needs a new session.
  private func isIntact(_ running: Session) async -> Bool {
    for transport in running.transports where await transports.hasFailed(transport) {
      log.warning("A bridge transport failed while the app was away; the session restarts")
      return false
    }
    for (key, port) in openPorts.withLock({ Array($0) }) where !(await portProbe.accepts(port)) {
      // A port given back while it was asked refuses, and says nothing about the session
      guard openPorts.withLock({ $0[key] }) == port else { continue }
      log.warning("A SOCKS port stopped answering while the app was away; the session restarts")
      return false
    }
    return true
  }

  /// What a launch starts: the route of `rung` on `ladder`, and what the session carries from the
  /// one before it.
  private struct Plan {
    var choice: TorBridgeChoice
    var ladder: [TorBridgeSetting]
    var rung: Int
    var patience: Int
    var directFailed: Bool
    var unreachable: Bool
    var interrupted: Bool

    init(
      choice: TorBridgeChoice, ladder: [TorBridgeSetting], rung: Int = 0, patience: Int = 1,
      directFailed: Bool = false, unreachable: Bool = false, interrupted: Bool = false
    ) {
      self.choice = choice
      self.ladder = ladder
      self.rung = rung
      self.patience = patience
      self.directFailed = directFailed
      self.unreachable = unreachable
      self.interrupted = interrupted
    }

    /// The session as it runs, to start it again on the same route.
    init(of session: Session) {
      self.init(
        choice: session.choice, ladder: session.ladder, rung: session.rung,
        patience: session.watch.patience, directFailed: session.directFailed,
        unreachable: session.unreachable, interrupted: session.interrupted)
    }

    var route: TorBridgeSetting { ladder[rung] }
  }

  /// The plan of a session that starts from nothing. A session held only by a wake pass uses the
  /// remembered route and never probes direct, and does not count as the process's cold start. Nor
  /// does one for an answered ring, whose person waits: the route that worked last goes first.
  private func freshPlan(_ choice: TorBridgeChoice) -> Plan {
    let trigger: TorRoutePolicy.Trigger =
      if holds == [.wake] {
        .wakeOnly
      } else {
        directProbed || holds.contains(.ring) ? .start : .coldStart
      }
    if trigger == .coldStart { directProbed = true }
    return Plan(
      choice: choice, ladder: ladder(choice, trigger), patience: carried?.patience ?? 1,
      unreachable: carried?.unreachable ?? false)
  }

  private func ladder(_ choice: TorBridgeChoice, _ trigger: TorRoutePolicy.Trigger)
    -> [TorBridgeSetting]
  {
    TorRoutePolicy.ladder(
      choice: choice, memory: memory.read(), trigger: trigger, nowMs: now())
  }

  /// A running client gets another choice: keeps its route when the choice allows it, else starts
  /// from the top of the new ladder.
  private func adopt(_ choice: TorBridgeChoice, _ running: Session) async throws {
    let keeps =
      running.route == choice.bridge || (running.route == .none && choice.webtunnel == nil)
    guard keeps else {
      try await relaunch(freshPlan(choice))
      return
    }
    var kept = running
    kept.choice = choice
    kept.unreachable = false
    kept.interrupted = false
    kept.watch.patience = 1
    kept.ladder = [running.route] + ladder(choice, .start).filter { $0 != running.route }
    kept.rung = 0
    session = kept
    publishRoute()
  }

  /// Ends the session and starts `plan`, with every hold kept and no `off` in between.
  private func relaunch(_ plan: Plan, needsHold: Bool = false) async throws {
    await Task { await self.shutDown(wipe: false, publishOff: false) }.value
    // A release that came while the old session stopped ends the move
    if needsHold, holds.isEmpty {
      hub.set(.off)
      online = true
      publishRoute()
      return
    }
    if onionHosts.isEmpty {
      _ = fail(Self.codeNoOnionHosts)
      return
    }
    try await launch(plan)
  }

  private static func reportBootstrap(_ percent: Int, on route: TorBridgeSetting) {
    let transport =
      switch route {
      case .none: 0
      case .snowflake: 1
      case .webtunnel: 2
      }
    Diag.event(.torBootstrap, (.pct, percent), (.transport, transport))
  }

  private func launch(_ plan: Plan) async throws {
    Self.reportBootstrap(0, on: plan.route)
    let changes = network.changes
    nextGeneration += 1
    let generation = nextGeneration
    var progress = LaunchProgress()
    online = network.isOnline
    do {
      try await launchSteps(plan, generation: generation, changes: changes, progress: &progress)
    } catch {
      await Task { [progress] in await self.abandon(progress) }.value
      throw error
    }
    if session == nil {
      carried = (plan.patience, plan.unreachable)
      await Task { [progress] in await self.abandon(progress) }.value
    }
    publishRoute()
  }

  /// What a start did before it ended, so that an end short of a running client undoes it.
  private struct LaunchProgress: Sendable {
    var transportsRun = false
    var listenerSet = false
    var engineStarted = false
  }

  /// The steps of a start. A step that cannot go on sets the failed status and returns with no
  /// session; the caller then undoes what ran. A throw is a cancellation, which undoes it the same.
  private func launchSteps(
    _ launching: Plan, generation: UInt64, changes: UInt64, progress: inout LaunchProgress
  ) async throws {
    let bridges = launching.route
    hub.set(.bootstrapping(percent: 0))
    do {
      try directories.prepare(fileManager)
    } catch {
      _ = fail(Self.codeStateDirectory)
      return
    }
    let plan: TorBridgePlan
    do {
      plan = try TorBridgePlan.of(bridges) { try engine.builtinSnowflakeBridgeLines() }
    } catch {
      _ = fail(codeOf(error))
      return
    }
    var endpoints: [BridgeEndpoint] = []
    for transport in plan.transports {
      progress.transportsRun = true
      do {
        endpoints.append(
          BridgeEndpoint(transport: transport, port: try await transports.start(transport)))
      } catch let error as BridgeTransportError {
        _ = fail(error.code)
        return
      }
      try Task.checkCancellation()
    }
    hub.listen(generation: generation)
    let hub = hub
    progress.listenerSet = true
    do {
      try engine.setStatusListener { event in hub.report(generation: generation, event: event) }
      try await engine.start(
        TorStartConfig(
          stateDir: directories.statePath,
          cacheDir: directories.cachePath, onionHosts: onionHosts.hosts,
          bridgeLines: plan.bridgeLines, endpoints: endpoints))
    } catch let error as TorEngineError {
      _ = fail(error.code)
      return
    }
    progress.engineStarted = true
    // The client has made its files by now; a cancel from here on stops it, in `abandon`
    try Task.checkCancellation()
    protectFiles()
    session = Session(
      generation: generation, plan: launching, transports: plan.transports,
      transportsRun: progress.transportsRun, changes: changes)
    runningGeneration.withLock { $0 = generation }
    if asleep { applyDormant() }
    supervise(generation)
    // A change that settled while this client started, with nobody listening, is not lost
    if network.changes != changes {
      Task { await self.handleNetworkChange(generation) }
    }
  }

  /// What a start that did not finish leaves behind: no listener, no client, no transport. The
  /// status was set by whoever failed the start, or is `off` after a cancel.
  private func abandon(_ progress: LaunchProgress) async {
    hub.stopListening()
    if progress.listenerSet { removeListener() }
    if progress.engineStarted { await stopEngine() }
    if progress.transportsRun { await transports.stopAll() }
    if case .failed = hub.current { return }
    hub.set(.off)
  }

  private func fail(_ code: String) -> TorStatus {
    log.warning("Tor did not start: \(code)")
    let status = TorStatus.failed(code: code)
    hub.set(status)
    return status
  }

  private func applyDormant() {
    do {
      try engine.setDormant(true)
    } catch {
      log.warning("Dormant not applied: \(codeOf(error))")
    }
  }

  // MARK: - Route supervision

  private static let tickPeriod = Duration.seconds(1)

  /// Starts what follows the session of `generation`: the status, the default network and, while
  /// the client is not ready, the clock. Each ends with the session.
  private func supervise(_ generation: UInt64) {
    let updates = hub.updates()
    let events = network.events()
    watchers = [
      Task { [weak self] in
        for await _ in updates { await self?.observe(generation) }
      },
      Task { [weak self] in
        for await event in events {
          guard let controller = self else { return }
          switch event {
          case .online(let isOnline):
            await controller.setOnline(isOnline, generation: generation)
          // The move runs on a task of its own: it ends this one
          case .changed: await Task { await controller.handleNetworkChange(generation) }.value
          }
        }
      },
    ]
    startTicker(generation)
  }

  private func startTicker(_ generation: UInt64) {
    ticker?.cancel()
    ticker = nil
    guard !asleep, online else { return }
    let sleep = sleep
    ticker = Task { [weak self] in
      while !Task.isCancelled {
        do { try await sleep(Self.tickPeriod) } catch { return }
        guard let self else { return }
        // A client that sleeps or has no network has nothing to count: no wake-up each second
        if await self.parkTicker() { return }
        guard await self.tick(Self.tickPeriod, generation: generation) else { return }
      }
    }
  }

  /// Ends the clock while the client sleeps or the phone is offline; `resumeTicker` restarts it.
  private func parkTicker() -> Bool {
    guard asleep || !online, !Task.isCancelled else { return false }
    ticker = nil
    return true
  }

  private func resumeTicker() {
    guard let running = session, ticker == nil, !asleep, online, hub.current != .ready else {
      return
    }
    startTicker(running.generation)
  }

  private func setOnline(_ isOnline: Bool, generation: UInt64) {
    guard var current = session, current.generation == generation else { return }
    if isOnline && !online {
      current.watch.onOnline()
      session = current
    } else if !isOnline && current.rung > 0 {
      current.interrupted = true
      session = current
    }
    online = isOnline
    publishRoute()
    resumeTicker()
  }

  /// Takes the status the hub holds into the attempt, and on `ready` what a working route teaches:
  /// patience is 1 again, and the memory follows `TorRoutePolicy`.
  private func observe(_ generation: UInt64) {
    guard var current = session, current.generation == generation else { return }
    let status = hub.current
    current.watch.onStatus(status)
    if status == .ready {
      if !current.readyHandled {
        current.readyHandled = true
        Self.reportBootstrap(100, on: current.route)
        current.watch.patience = 1
        current.unreachable = false
        carried = nil
        let stored = memory.read()
        let next = TorRoutePolicy.memoryAfterReady(
          route: current.route, choice: current.choice, directFailed: current.directFailed,
          memory: stored, nowMs: now())
        if next != stored { memory.write(next) }
      }
    } else {
      current.readyHandled = false
      if ticker == nil { startTicker(generation) }
    }
    session = current
    publishRoute()
  }

  /// Counts `elapsed` of this session's time and moves the route when it is judged blocked.
  /// Returns whether the clock goes on: false once the session is over, replaced, or ready.
  func tick(_ elapsed: Duration, generation: UInt64? = nil) async -> Bool {
    guard let current = session, generation == nil || current.generation == generation else {
      return false
    }
    observe(current.generation)
    guard var counting = session else { return false }
    if hub.current == .ready {
      ticker = nil
      return false
    }
    let parts = elapsed.components
    let ms = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
    counting.watch.tick(elapsedMs: ms, online: online, asleep: asleep)
    let blocked = counting.watch.isBlocked
    session = counting
    if blocked { await Task { await self.advance(counting.generation) }.value }
    return session?.generation == counting.generation
  }

  /// A verdict: the next rung, or a new round with doubled patience when the ladder is spent.
  private func advance(_ generation: UInt64) async {
    try? await lifecycle.withLock {
      guard var blocked = session, blocked.generation == generation, !holds.isEmpty,
        blocked.watch.isBlocked
      else { return }
      log.warning(
        "Route blocked: \(blocked.route), \(blocked.watch.trigger ?? "?"), \(blocked.watch.activeSeconds) s"
      )
      // A route that had been ready was lost, not blocked: nothing is learned from it
      if blocked.route == .none && !blocked.watch.hasBeenReady {
        blocked.directFailed = true
        let stored = memory.read()
        let next = TorRoutePolicy.memoryAfterDirectBlocked(memory: stored, nowMs: now())
        if next != stored { memory.write(next) }
      }
      var plan = Plan(of: blocked)
      plan.directFailed = blocked.directFailed
      if blocked.rung + 1 < blocked.ladder.count {
        plan.rung += 1
      } else {
        plan.ladder = ladder(blocked.choice, .round)
        plan.rung = 0
        plan.patience = min(2 * blocked.watch.patience, TorRouteWatch.patienceMax)
        // A round that lost the network after a route had been judged says nothing of them all
        // together
        plan.unreachable = blocked.unreachable || !blocked.interrupted
        plan.interrupted = false
        plan.directFailed = false
      }
      try await relaunch(plan, needsHold: true)
    }
  }

  private func handleNetworkChange(_ generation: UInt64) async {
    try? await lifecycle.withLock {
      // The session of that generation, or the one that replaced it after the change settled
      guard var current = session, !holds.isEmpty,
        current.generation == generation || current.changes != network.changes
      else { return }
      if asleep {
        current.networkChangedWhileAsleep = true
        session = current
        return
      }
      try await relaunch(networkPlan(current), needsHold: true)
    }
  }

  private func relaunchForNetwork(generation: UInt64) async {
    try? await lifecycle.withLock {
      guard let current = session, current.generation == generation,
        current.networkChangedWhileAsleep, !holds.isEmpty, !asleep
      else { return }
      try await relaunch(networkPlan(current), needsHold: true)
    }
  }

  /// A new network starts from the top of its ladder with fresh patience.
  /// A pass that only the wake holds keeps does not spend its budget on a direct probe.
  private func networkPlan(_ current: Session) -> Plan {
    let trigger: TorRoutePolicy.Trigger = holds == [.wake] ? .wakeOnly : .networkChanged
    return Plan(choice: current.choice, ladder: ladder(current.choice, trigger))
  }

  private func publishRoute() {
    let current = session
    routeHub.set(
      TorRoute(
        via: current?.route,
        offline: !online, unreachable: current?.unreachable ?? false))
  }

  // MARK: - Stop and wipe

  private func shutDown(wipe: Bool, publishOff: Bool = true) async {
    let ended = session
    session = nil
    ticker?.cancel()
    ticker = nil
    for watcher in watchers { watcher.cancel() }
    watchers = []
    runningGeneration.withLock { $0 = 0 }
    openPorts.withLock { $0.removeAll() }
    hub.stopListening()
    if ended != nil { removeListener() }
    do {
      if wipe && ended != nil {
        try await engine.wipe()
      } else if wipe && directories.exists(fileManager) {
        // A process that never started Tor and has no Tor directory has nothing to wipe, and makes no native call
        try await engine.wipePaths(
          stateDir: directories.statePath,
          cacheDir: directories.cachePath)
      } else if !wipe && ended != nil {
        try await engine.stop()
      }
    } catch {
      log.warning("Tor \(wipe ? "wipe" : "stop") failed: \(codeOf(error))")
    }
    if ended?.transportsRun == true { await transports.stopAll() }
    if wipe {
      // The native wipe leaves no file; this is the backstop for a library that did not do it
      if !directories.deleteAll(fileManager) { log.warning("The Tor directory was not deleted") }
    } else if ended != nil {
      protectFiles()
    }
    guard publishOff else { return }
    hub.set(.off)
    online = true
    publishRoute()
  }

  private func stopEngine() async {
    do {
      try await engine.stop()
    } catch {
      log.warning("Tor stop failed: \(codeOf(error))")
    }
  }

  private func removeListener() {
    do {
      try engine.setStatusListener(nil)
    } catch {
      log.warning("Listener not removed: \(codeOf(error))")
    }
  }

  private func protectFiles() {
    do {
      try directories.protect(fileManager)
    } catch {
      log.warning("The Tor files were not protected: \(Self.typeName(of: error))")
    }
  }

  /// A stop or a wipe, taken under the lifecycle lock. It runs on a task of its own, which no
  /// caller's cancellation reaches, so it neither gives up while it waits for the lock nor is cut
  /// short once it has begun.
  private func shutDownExclusively(wipe: Bool) async {
    do {
      try await lifecycle.withLock {
        await shutDown(wipe: wipe)
        // Under the lock, so that no start can learn a route between the wipe and its forgetting
        carried = nil
        if wipe { memory.write(nil) }
      }
    } catch {
      log.warning("Tor \(wipe ? "wipe" : "stop") did not run: \(Self.typeName(of: error))")
    }
  }

  private nonisolated func codeOf(_ error: any Error) -> String {
    (error as? TorEngineError)?.code ?? Self.typeName(of: error)
  }

  /// The type of `error`, which names no value: an error's text can quote a path.
  private nonisolated static func typeName(of error: any Error) -> String {
    String(describing: type(of: error))
  }

  private struct Session {
    let generation: UInt64
    var choice: TorBridgeChoice
    var ladder: [TorBridgeSetting]
    var rung: Int
    var watch: TorRouteWatch
    var directFailed: Bool
    var unreachable: Bool
    /// The phone lost its network after a route of this round had been judged.
    var interrupted: Bool
    /// The transports the session started, by name.
    let transports: [String]
    let transportsRun: Bool
    var readyHandled = false
    /// The default network changed while the client slept: it starts again at the wake.
    var networkChangedWhileAsleep = false
    /// How many settled changes the network had when the client began to start.
    let changes: UInt64

    init(
      generation: UInt64, plan: Plan, transports: [String], transportsRun: Bool, changes: UInt64
    ) {
      self.changes = changes
      self.generation = generation
      choice = plan.choice
      ladder = plan.ladder
      rung = plan.rung
      watch = TorRouteWatch(route: plan.route, patience: plan.patience)
      directFailed = plan.directFailed
      unreachable = plan.unreachable
      interrupted = plan.interrupted
      self.transports = transports
      self.transportsRun = transportsRun
    }

    var route: TorBridgeSetting { ladder[rung] }
  }
}

/// The route of the Tor client, as the app reads it. `via` is nil while nothing runs.
public struct TorRoute: Sendable, Equatable {
  public let via: TorBridgeSetting?

  /// The phone has no default network.
  public let offline: Bool

  /// A full round of routes has failed, the network there throughout, and Nyx keeps trying.
  public let unreachable: Bool

  public init(
    via: TorBridgeSetting? = nil, offline: Bool = false,
    unreachable: Bool = false
  ) {
    self.via = via
    self.offline = offline
    self.unreachable = unreachable
  }
}

/// The route and who follows it: the value and a stream of its changes, newest first for a reader
/// that is behind.
final class TorRouteHub: Sendable {
  private struct State {
    var current = TorRoute()
    var next: UInt64 = 0
    var subscribers: [UInt64: AsyncStream<TorRoute>.Continuation] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var current: TorRoute { state.withLock { $0.current } }

  func updates() -> AsyncStream<TorRoute> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: TorRoute.self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state -> UInt64 in
      state.next += 1
      state.subscribers[state.next] = continuation
      continuation.yield(state.current)
      return state.next
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
    }
    return stream
  }

  func set(_ route: TorRoute) {
    state.withLock { state in
      guard state.current != route else { return }
      state.current = route
      for continuation in state.subscribers.values { continuation.yield(route) }
    }
  }
}

/// A memory that keeps nothing, for a controller built without one.
struct NoTorBridgeMemory: TorBridgeMemoryStore {
  func read() -> TorBridgeMemory? { nil }
  func write(_ memory: TorBridgeMemory?) {}
}

/// The key navia-tor sees for the caller's `isolationKey`: the lowercase hex SHA-256 of its UTF-8
/// bytes, 64 characters whatever the length of the key. The same key gives the same value, so the
/// same port, and two keys do not share one.
func nativeIsolationKey(_ isolationKey: String) -> String {
  SHA256.hash(data: Data(isolationKey.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Why Tor runs: what asks for it with `TorController.hold`.
public enum TorHold: Sendable, Hashable {
  /// A whistle that is not closed, or one being started (`WhistleLinks`); held until the session
  /// ends.
  case whistles

  /// A mailbox of the maximum anonymity mode that is open, or being started (`MailboxLinks`); held
  /// until the session ends.
  case mailboxes

  /// The main account's socket and blobs while "Use Tor for all chats" is on
  /// (`MainOnionRoute`); held until the session ends or the person turns the route off.
  case main

  /// A ring the person answered (`RingTorWarmup`), from the Answer until its call is read or the
  /// ring is over.
  case ring

  /// The closed app's read of the wake log (`WakeLogPass`), for the length of one refresh task.
  case wake

  /// The signed directory or a logo being fetched; held until the session ends.
  case directory

  /// The payment tokens being asked of the issuer; held until the request is answered or has
  /// failed on every route.
  case pay

  /// The diagnostic report being sent to the mediator; held until the request is answered or has
  /// failed.
  case diag

  /// One opening of the Tor settings screen, from its own start until the person leaves it. Each
  /// opening has its own id, so a release that was queued by a screen that is gone cannot end the
  /// hold of the one opened after it.
  case settings(UUID)
}

/// An open loopback port and the session it belongs to; it ends with the session. `username` is
/// the key the native client knows the port by, the SOCKS username of every connection to it.
public struct TorPort: Sendable, Equatable, CustomStringConvertible {
  /// The loopback port of the SOCKS5 listener, on 127.0.0.1.
  public let number: UInt16

  let generation: UInt64

  let username: String

  init(number: UInt16, generation: UInt64, username: String) {
    self.number = number
    self.generation = generation
    self.username = username
  }

  public var description: String { "TorPort(\(number))" }
}

/// What `TorHttp` needs of the controller; a test hands in its own.
public protocol TorPorts: Sendable {
  /// The SOCKS5 port of `isolationKey`'s own circuits.
  ///
  /// - Throws: `TorNotRunningError` when no session runs, `TorIsolationKeyError` for a blank key,
  ///   `TorEngineError` when the native client refuses the port (`too_many_ports`, ...).
  func openPort(isolationKey: String) async throws -> TorPort

  func closePort(isolationKey: String)

  /// Whether the session that opened `port` still runs.
  func isCurrent(_ port: TorPort) -> Bool

  /// The SOCKS5 username and password of `port` now: its key and the session's secret, which is
  /// new on every start. A caller hands it to one connection and drops it; it never keeps it.
  ///
  /// - Throws: `TorNotRunningError` when the session of `port` has ended, `TorEngineError` when
  ///   the native client has no secret (`not_started`).
  func socksLogin(_ port: TorPort) throws -> TorSocksLogin
}

/// The RFC 1929 login of one SOCKS5 connection to navia-tor: the key the port was opened with and
/// the session's secret. It prints and reflects nothing, so neither can reach a log or a failure
/// message through string interpolation or `dump`.
public struct TorSocksLogin: Sendable, CustomStringConvertible, CustomReflectable {
  let username: String
  let password: String

  public var description: String { "TorSocksLogin" }

  public var customMirror: Mirror { Mirror(self, children: []) }
}

/// A Tor call that needs a running client came while none was.
public struct TorNotRunningError: Error, Sendable, Equatable, CustomStringConvertible {
  public init() {}

  public var description: String { "Tor is not running" }
}

/// Tor was asked to start before the person chose a privacy level.
public struct TorLevelNotChosenError: Error, Sendable, Equatable {
  public init() {}
}

/// An isolation key is blank.
public struct TorIsolationKeyError: Error, Sendable, Equatable, CustomStringConvertible {
  public init() {}

  public var description: String { "The isolation key is blank" }
}
