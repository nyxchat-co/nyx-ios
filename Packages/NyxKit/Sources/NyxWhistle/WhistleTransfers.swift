import Foundation
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxTor
import os

/// Runs the transfers of the whistle lane (`docs/protocols/attachments.md`), the whistle threads
/// and the chats with a mailbox: the preparation, the upload and the descriptor of an attachment
/// message, and the download a tap started, through a `TransferRunner` that reads that lane's
/// queue (`TransferLane.whistle`) alone. The port of nyx-android's `WhistleTransfers`.
///
/// - **Foreground only.** A pass runs while the app is visible. When the app leaves the foreground
///   the pass in flight is cancelled (what landed is stored, and the grant and the offset resume
///   it), and the next foregrounding starts it again. No platform job, notification or background
///   work is made for an item of this lane: the platform scheduler is never asked, so its
///   transfer outlives neither the foreground nor the process.
/// - **Three loops for each chat.** What prepares, what sends (the upload and the descriptor) and
///   what a tap started (the download) run as passes of their own. Preparation reaches no network,
///   so it starts at once and holds no turn; a tap does not wait behind an upload that takes
///   minutes.
/// - **Accounts that must not be seen together** (a whistle account at every level, a mailbox at
///   Maximum) reach the network one chat at a time (`ChatTurns`): a turn starts a gap after the
///   one before ended, brings its own link up, and lasts until its upload and its download have
///   ended. A mailbox's turn also waits until the main account has nothing left to send. A turn
///   whose link does not come up in `linkWait`, or that leaves work behind, comes again after
///   `firstAgain`, doubling to `maxRetry`, or at that link's authentication; while Tor is down its
///   dial is given up, so the links do not all come up as Tor returns. Nothing goes without a
///   turn but what the person just did in that one chat: not an authentication, not a sweep, not
///   the PIN, not a retry. A mailbox below Maximum is like any other chat: its passes run side by
///   side.
/// - **What the person just sent or tapped** runs at once, and again as soon as the link it brought
///   up is up, until it has left.
/// - **The app lock, a logout and the background** drop every turn and pass; the next
///   foregrounding and the PIN read the queue again.
public final class WhistleTransfers: WhistleTransferDriver, Sendable {
  static let preparePhases: Set<TransferPhase> = [.prepare]
  static let sendPhases: Set<TransferPhase> = [.upload]
  static let downloadPhases: Set<TransferPhase> = [.download]

  static let retryAfterError: Duration = .seconds(30)
  static let minRetry: Duration = .seconds(5)
  static let maxRetry: Duration = .seconds(300)

  /// The longest a turn, or a send by hand, waits for its link.
  public static let linkWait: Duration = .seconds(90)

  /// How often one turn brings its link up again, when it closed under the passes.
  static let turnRounds = 3

  /// The least of the time a turn waits for the main account's upload, drawn between this and twice
  /// it so that no fixed time says when the wait began; and how often it looks.
  static let mainWait: Duration = .seconds(10 * 60)
  static let mainLook: Duration = .seconds(1)

  /// One loop of passes over `phases` of the conversation `conversationId`: conflated, so one look
  /// at the queue answers any number of kicks that came before it.
  private final class Loop: Sendable {
    let conversationId: String
    let phases: Set<TransferPhase>
    let wakeUps: AsyncStream<Void>
    let wake: AsyncStream<Void>.Continuation

    /// The wait before the retry a pass asked for.
    let retry = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    init(conversationId: String, phases: Set<TransferPhase>) {
      self.conversationId = conversationId
      self.phases = phases
      (wakeUps, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }
  }

  private struct Loops {
    let prepare: Loop
    let send: Loop
    let download: Loop

    var all: [Loop] { [prepare, send, download] }
  }

  private enum PassEnd {
    case done
    case retry
    case cancelled
  }

  private struct State {
    var loops: [CodeUnitKey: Loops] = [:]
    var tasks: [Task<Void, Never>] = []
    var waking: Task<Void, Never>?

    /// The turns and the waits for a link that have not ended.
    var passing: [UInt64: Task<Void, Never>] = [:]
    var nextPassing: UInt64 = 0

    /// Chats with a turn that has not come yet.
    var queued: Set<CodeUnitKey> = []

    /// Chats in which something the person just did has not left yet.
    var byHand: Set<CodeUnitKey> = []

    /// The chats whose turn left work: how many times in a row, and the wait before each comes
    /// again.
    var again: [CodeUnitKey: (attempt: Int, task: Task<Void, Never>?)] = [:]

    /// The main account's upload did not end in the time a turn waits for it: no turn waits for it
    /// again until it has nothing to send.
    var mainStuck = false

    var enabled = true
    var started = false
  }

  private let runner: @Sendable () throws -> any WhistleLanePasses
  private let session: any SessionUsableCheck
  private let visibility: any WhistleVisibility
  private let authentications: @Sendable () -> AsyncStream<String>
  private let isUp: @Sendable (String) -> Bool
  private let awaitUp: @Sendable (String) async -> Bool
  private let awaitUpInTurn: @Sendable (String) async -> Bool
  private let giveUp: @Sendable (String) -> Void
  private let writesNothing: @Sendable (String) async -> Bool
  private let thread: @Sendable (String) async throws -> WhistleThread?
  private let maximum: @Sendable () -> Bool
  private let mainSending: @Sendable () async -> Bool
  private let turns: ChatTurns
  private let tor: any WhistleTor
  private let clock: any Clock<Duration>
  private let log = NyxLog(.whistles)
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The transfers of the lane, woken by the authentications `control` announces.
  public convenience init(
    runner: @escaping @Sendable () throws -> any WhistleLanePasses, session: any SessionUsableCheck,
    visibility: any WhistleVisibility, control: any WhistleControl,
    isUp: @escaping @Sendable (String) -> Bool,
    awaitUp: @escaping @Sendable (String) async -> Bool,
    awaitUpInTurn: @escaping @Sendable (String) async -> Bool,
    giveUp: @escaping @Sendable (String) -> Void,
    writesNothing: @escaping @Sendable (String) async -> Bool, threads: any WhistleThreads,
    maximum: @escaping @Sendable () -> Bool, mainSending: @escaping @Sendable () async -> Bool,
    turns: ChatTurns, tor: any WhistleTor
  ) {
    self.init(
      runner: runner, session: session, visibility: visibility,
      authentications: { control.authentications() }, isUp: isUp, awaitUp: awaitUp,
      awaitUpInTurn: awaitUpInTurn, giveUp: giveUp, writesNothing: writesNothing,
      thread: { try await threads.thread(conversationId: $0) }, maximum: maximum,
      mainSending: mainSending, turns: turns, tor: tor, clock: ContinuousClock())
  }

  init(
    runner: @escaping @Sendable () throws -> any WhistleLanePasses, session: any SessionUsableCheck,
    visibility: any WhistleVisibility,
    authentications: @escaping @Sendable () -> AsyncStream<String>,
    isUp: @escaping @Sendable (String) -> Bool,
    awaitUp: @escaping @Sendable (String) async -> Bool,
    awaitUpInTurn: @escaping @Sendable (String) async -> Bool,
    giveUp: @escaping @Sendable (String) -> Void,
    writesNothing: @escaping @Sendable (String) async -> Bool,
    thread: @escaping @Sendable (String) async throws -> WhistleThread?,
    maximum: @escaping @Sendable () -> Bool, mainSending: @escaping @Sendable () async -> Bool,
    turns: ChatTurns, tor: any WhistleTor, clock: any Clock<Duration>
  ) {
    self.runner = runner
    self.session = session
    self.visibility = visibility
    self.authentications = authentications
    self.isUp = isUp
    self.awaitUp = awaitUp
    self.awaitUpInTurn = awaitUpInTurn
    self.giveUp = giveUp
    self.writesNothing = writesNothing
    self.thread = thread
    self.maximum = maximum
    self.mainSending = mainSending
    self.turns = turns
    self.tor = tor
    self.clock = clock
  }

  deinit {
    let (tasks, loops) = state.withLock {
      (
        $0.tasks + Array($0.passing.values) + $0.again.values.compactMap(\.task)
          + [$0.waking].compactMap { $0 },
        $0.loops.values.flatMap { $0.all }
      )
    }
    for task in tasks { task.cancel() }
    for loop in loops {
      loop.retry.withLock { $0?.cancel() }
      loop.wake.finish()
    }
  }

  var heldTasks: Int {
    state.withLock { $0.tasks.count + $0.passing.count + ($0.waking == nil ? 0 : 1) }
  }

  public func kick(conversationId: String, for work: WhistleWork) {
    guard state.withLock({ $0.enabled }) else { return }
    start()
    let loops = loopsOf(conversationId)
    let key = CodeUnitKey(conversationId)
    switch work {
    case .sentByHand:
      state.withLock { _ = $0.byHand.insert(key) }
      loops.prepare.wake.yield()
      runAtOnce(loops.send)
    case .tappedDownload:
      state.withLock { _ = $0.byHand.insert(key) }
      runAtOnce(loops.download)
    case .queued:
      // What nobody just did in this chat takes its turn, with whatever else the chat has waiting.
      // What the person did there before and has not left yet still goes at once
      loops.prepare.wake.yield()
      track { [weak self] in await self?.offer(conversationId) }
    }
  }

  public func cancelRunning(messageId: String?) {
    cancelPasses(messageId: messageId)
  }

  public func stop() {
    state.withLock { $0.enabled = false }
    pause()
  }

  public func resume() {
    state.withLock { $0.enabled = true }
    start()
    takeAll()
  }

  /// Reads the queue and takes up every chat that has work: what needs preparing is prepared at
  /// once, and what needs the network goes, held accounts in turns.
  private func takeAll() {
    let task = Task.detached { [weak self] in
      guard let self else { return }
      for conversationId in await working() {
        loopsOf(conversationId).prepare.wake.yield()
        await offer(conversationId)
      }
    }
    state.withLock { $0.waking = task }
  }

  /// The link of the account `did` has authenticated: its chats' work is taken up again.
  private func authenticated(_ did: String) async {
    for conversationId in await working() {
      // A thread that cannot be read is taken up by the next event
      guard let thread = try? await thread(conversationId),
        KotlinText.equals(thread.whistleDid, did)
      else { continue }
      await offer(conversationId)
    }
  }

  private func working() async -> Set<String> {
    guard state.withLock({ $0.enabled }), session.checkSessionUsable() else { return [] }
    do {
      return try await runner().conversationsWithWork()
    } catch {
      // The type only; the next event reads the queue again
      if !(error is CancellationError) {
        log.error("Whistle transfers not listed: \(errorTypeName(error))")
      }
      return []
    }
  }

  /// Whether the account of `thread` reaches the network in turns only.
  private func isHeld(_ thread: WhistleThread) -> Bool {
    thread.isOpen && (!thread.isMailbox || maximum())
  }

  /// Takes up the network work of `conversationId`, which nothing in that chat asked for just now:
  /// a held account's in its turn, any other's at once, on `loops` when they are named.
  private func offer(_ conversationId: String, on loops: [Loop]? = nil) async {
    let thread: WhistleThread?
    do {
      thread = try await self.thread(conversationId)
    } catch {
      log.error("Whistle transfers not placed: \(errorTypeName(error))")
      return
    }
    if let thread, isHeld(thread), !isByHand(conversationId) {
      takeTurn(conversationId)
    } else {
      let own = loopsOf(conversationId)
      for loop in loops ?? [own.send, own.download] { loop.wake.yield() }
    }
  }

  private func isByHand(_ conversationId: String) -> Bool {
    state.withLock { $0.byHand.contains(CodeUnitKey(conversationId)) }
  }

  /// Runs `loop` now, and again once the chat's link is up: what the person just sent or tapped.
  private func runAtOnce(_ loop: Loop) {
    loop.wake.yield()
    track { [weak self] in
      guard let self, let thread = try? await thread(loop.conversationId), thread.isOpen,
        await awaitUp(thread.whistleDid), !Task.isCancelled
      else { return }
      loop.wake.yield()
    }
  }

  private func track(_ body: @escaping @Sendable () async -> Void) {
    state.withLock { state in
      guard state.enabled else { return }
      state.nextPassing &+= 1
      let id = state.nextPassing
      state.passing[id] = Task.detached { [weak self] in
        await body()
        self?.forget(id)
      }
    }
  }

  private func forget(_ id: UInt64) {
    state.withLock { $0.passing[id] = nil }
  }

  /// Puts `conversationId` in the line, unless it waits in it already.
  private func takeTurn(_ conversationId: String) {
    let key = CodeUnitKey(conversationId)
    state.withLock { state in
      guard state.enabled, state.queued.insert(key).inserted else { return }
      state.nextPassing &+= 1
      let id = state.nextPassing
      state.passing[id] = turns.take(
        ready: { [weak self] in await self?.turnIsDue(conversationId, id) ?? false },
        { [weak self] in await self?.turn(conversationId, id) ?? .idle })
    }
  }

  private var alive: Bool {
    state.withLock({ $0.enabled }) && visibility.isVisible() && session.checkSessionUsable()
  }

  /// The turn of `conversationId` has come: whether it has anything to reach the network for. A
  /// mailbox's also waits until the main account has nothing left to send, and a gap after that.
  private func turnIsDue(_ conversationId: String, _ id: UInt64) async -> Bool {
    var due = await needsNetwork(conversationId)
    if due, let thread = try? await thread(conversationId), thread.isMailbox {
      due = await mainIsDone()
      // What the main account last did, even just now, is not followed at once by a mailbox
      turns.owe()
    }
    if !due {
      leaveLine(conversationId)
      forget(id)
    }
    return due
  }

  /// Waits while the main account's lane has something to send, at most a time drawn over
  /// `mainWait`, and once for an upload that does not end; false when the turn was given up
  /// meanwhile.
  private func mainIsDone() async -> Bool {
    guard await mainSending() else {
      state.withLock { $0.mainStuck = false }
      return true
    }
    if state.withLock({ $0.mainStuck }) { return true }
    let bound = turns.spread(Self.mainWait)
    var waited: Duration = .zero
    while waited < bound {
      guard (try? await clock.sleep(for: Self.mainLook)) != nil else { return false }
      waited += Self.mainLook
      guard await mainSending() else { return true }
    }
    state.withLock { $0.mainStuck = true }
    return true
  }

  private func needsNetwork(_ conversationId: String) async -> Bool {
    guard alive else { return false }
    do {
      return try await runner().needsNetwork(conversationId: conversationId)
    } catch {
      log.error("Whistle transfers not read: \(errorTypeName(error))")
      return false
    }
  }

  /// One turn: the chat's link, then its upload, then its download, each to its end. The turn is
  /// this chat's from its dial to the end of its network work: a link that closes under the passes
  /// is brought up again within it.
  private func turn(_ conversationId: String, _ id: UInt64) async -> ChatTurns.Outcome {
    defer { forget(id) }
    // From here on, new work of the chat takes a turn of its own
    leaveLine(conversationId)
    // The waits before the turn may have taken long: what asked for it may have left since
    guard alive, !Task.isCancelled, await needsNetwork(conversationId) else { return .idle }
    var held: String?
    if let thread = try? await thread(conversationId), isHeld(thread) { held = thread.whistleDid }
    if let held {
      // Nothing is asked of a mailbox that writes nothing yet: no link is dialled for it, and no
      // turn rests on it. Its link-up that may write first takes the chat up again
      if await writesNothing(held) { return .idle }
      guard await awaitUpInTurn(held) else {
        // A link left dialling through an outage would come up with every other one as Tor returns
        if tor.status != .ready { giveUp(held) }
        // A turn given up says nothing about its link: no rest, and no return of its own
        guard alive, !Task.isCancelled else { return .idle }
        comeAgain(conversationId)
        return .stalled
      }
      // And the wait for the link may have: it authenticating can have sent what was left
      guard alive, !Task.isCancelled else { return .idle }
      guard await needsNetwork(conversationId) else {
        forgetAgain(conversationId)
        return .moved
      }
    }
    let before = tally(conversationId)
    let retried = await passes(conversationId, held: held)
    guard alive, !Task.isCancelled else { return .idle }
    let left = await needsNetwork(conversationId)
    let after = tally(conversationId)
    let moved = after.moved > before.moved
    // Progress starts the chat's returns over
    if moved || !left { forgetAgain(conversationId) }
    if left { comeAgain(conversationId) }
    let failed =
      retried || after.failed > before.failed || (left && held.map { !isUp($0) } == true)
    if !failed && (moved || !left) { return .moved }
    return moved ? .partly : .stalled
  }

  /// The passes of one turn over `conversationId`; true when one of them asked to be run again
  /// later.
  private func passes(_ conversationId: String, held: String?) async -> Bool {
    let loops = loopsOf(conversationId)
    var retried = false
    for _ in 0..<Self.turnRounds {
      for loop in [loops.send, loops.download] {
        guard alive, !Task.isCancelled else { return retried }
        if await runPass(loop) == .retry { retried = true }
      }
      guard !retried, let held, !isUp(held), await needsNetwork(conversationId),
        await awaitUpInTurn(held)
      else { break }
    }
    return retried
  }

  private func tally(_ conversationId: String) -> PassTally {
    (try? runner().tally(conversationId: conversationId)) ?? PassTally()
  }

  private func leaveLine(_ conversationId: String) {
    state.withLock { _ = $0.queued.remove(CodeUnitKey(conversationId)) }
  }

  /// Takes `conversationId` up once more, later each time, at a moment drawn at random.
  private func comeAgain(_ conversationId: String) {
    let key = CodeUnitKey(conversationId)
    state.withLock { state in
      guard state.enabled else { return }
      let before = state.again[key]
      before?.task?.cancel()
      let attempt = (before?.attempt ?? 0) + 1
      let wait = turns.comeBack(after: attempt)
      let task = Task.detached { [weak self, clock] in
        guard (try? await clock.sleep(for: wait)) != nil else { return }
        await self?.offer(conversationId)
      }
      state.again[key] = (attempt, task)
    }
  }

  private func forgetAgain(_ conversationId: String) {
    state.withLock { $0.again.removeValue(forKey: CodeUnitKey(conversationId)) }?.task?.cancel()
  }

  /// The loops of `conversationId`, started when first asked for.
  private func loopsOf(_ conversationId: String) -> Loops {
    let key = CodeUnitKey(conversationId)
    return state.withLock { state in
      if let loops = state.loops[key] { return loops }
      let loops = Loops(
        prepare: Loop(conversationId: conversationId, phases: Self.preparePhases),
        send: Loop(conversationId: conversationId, phases: Self.sendPhases),
        download: Loop(conversationId: conversationId, phases: Self.downloadPhases))
      state.loops[key] = loops
      for loop in loops.all {
        state.tasks.append(
          Task.detached { [weak self, wakeUps = loop.wakeUps] in
            for await _ in wakeUps {
              guard let self else { return }
              guard self.state.withLock({ $0.enabled }), visibility.isVisible() else { continue }
              if loop.phases == Self.preparePhases {
                await prepare(loop)
              } else if await runPass(loop) == .done {
                await forgetWhenLeft(loop.conversationId)
              }
            }
          })
      }
      return loops
    }
  }

  /// A pass of preparation, then what it made ready goes: at once after a send by hand.
  private func prepare(_ loop: Loop) async {
    if await runPass(loop) == .cancelled { return }
    if isByHand(loop.conversationId) {
      runAtOnce(loopsOf(loop.conversationId).send)
    } else {
      await offer(loop.conversationId)
    }
  }

  /// Once nothing of a chat waits any more, what comes to it next is not the person's by itself.
  private func forgetWhenLeft(_ conversationId: String) async {
    let key = CodeUnitKey(conversationId)
    guard isByHand(conversationId) else { return }
    do {
      let working = try await runner().conversationsWithWork()
      if !working.contains(where: { KotlinText.equals($0, conversationId) }) {
        state.withLock { _ = $0.byHand.remove(key) }
      }
    } catch {
      log.error("Whistle transfers not listed: \(errorTypeName(error))")
    }
  }

  private func runPass(_ loop: Loop) async -> PassEnd {
    guard session.checkSessionUsable() else { return .cancelled }
    let result: TransferPassResult
    do {
      result = try await runner().run(
        loop.phases, conversationId: loop.conversationId, onPhase: { _ in })
    } catch is CancellationError {
      return .cancelled
    } catch {
      // The type only; the next kick starts from what is stored
      log.error("Whistle transfer pass failed: \(errorTypeName(error))")
      result = .retry(afterMs: Self.retryAfterError.wholeMilliseconds)
    }
    guard case .retry(let afterMs) = result else {
      return result == .stopped || Task.isCancelled ? .cancelled : .done
    }
    // The wait asked for, or up to twice that: the mediator does not name the moment of the return
    let wait = turns.spread(min(max(.milliseconds(afterMs), Self.minRetry), Self.maxRetry))
    let waiting = Task.detached { [weak self, clock, tor, turns] in
      try? await clock.sleep(for: wait)
      if Task.isCancelled { return }
      if loop.phases == Self.preparePhases {
        loop.wake.yield()
        return
      }
      // Not before Tor is ready: a retry that ran while it was not would spend the item's passes on
      // the outage
      var waited = false
      for await status in tor.statusUpdates() {
        guard status == .ready else {
          waited = true
          continue
        }
        // What waited for Tor does not go the moment it is back
        if waited { turns.owe() }
        await self?.offer(loop.conversationId, on: [loop])
        return
      }
    }
    // One wait at a time: a pass that ends asking again replaces the one before
    loop.retry.withLock { retry in
      retry?.cancel()
      retry = waiting
    }
    return .retry
  }

  /// Starts the events that wake the lane, once.
  private func start() {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started
    }
    guard first else { return }
    let starts = visibility.starts
    let authentications = authentications()
    let stops = visibility.stops
    let torStatuses = tor.statusUpdates()
    let torReady = tor.status == .ready
    let tasks = [
      Task.detached { [turns] in
        var wasReady = torReady
        for await status in torStatuses {
          let ready = status == .ready
          // Tor is back: the links that waited for it connect now, and no turn follows at once
          if ready && !wasReady { turns.owe() }
          wasReady = ready
        }
      },
      Task.detached { [weak self] in for await _ in starts { self?.takeAll() } },
      Task.detached { [weak self] in
        for await did in authentications { await self?.authenticated(did) }
      },
      Task.detached { [weak self] in for await _ in stops { self?.pause() } },
    ]
    state.withLock { $0.tasks.append(contentsOf: tasks) }
  }

  /// Drops every turn, wait and pass: the background, the app lock or a logout.
  private func pause() {
    let passing = state.withLock { state in
      let passing = Array(state.passing.values) + state.again.values.compactMap(\.task)
      state.passing = [:]
      state.queued = []
      state.byHand = []
      state.again = [:]
      state.mainStuck = false
      return passing
    }
    for task in passing { task.cancel() }
    // What connects next, at a return or an unlock, is not followed at once by a turn
    turns.owe()
    cancelPasses(messageId: nil)
  }

  private func cancelPasses(messageId: String?) {
    guard state.withLock({ $0.started }) else { return }
    do {
      try runner().cancelRunning(messageId: messageId)
    } catch {
      log.error("Whistle transfers not stopped: \(errorTypeName(error))")
    }
  }
}
