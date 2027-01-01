import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// One pass over the transfer queue (`docs/protocols/attachments.md`, "On the device"), run by a
/// transfer job.
///
/// **The session gate.** A pass checks `sessionUsable` (`SessionUsableCheck`) before anything else,
/// and again before each message. Everything that touches storage, the queue in SQLCipher, the
/// preparer and the uploader, the dispatch and the socket, is built on first use and only after
/// that check, so a job the system starts in a process with no session opens neither SQLCipher nor
/// Navia and ends (`TransferPassResult.noSession`); the next PIN reschedules what is left.
///
/// **The queue** is read from SQLCipher, never from the job: every `SENDING` message with an item
/// to prepare, upload or send, oldest first. For each message, a pass that prepares encrypts its
/// `PREPARING` items (`ItemPreparer`); a pass that uploads uploads its `ENCRYPTED` and `UPLOADING`
/// items (`ItemUploader`) and, once every item is `UPLOADED`, sends its descriptor through the chat
/// send path (`AttachmentDispatch`). A pass that only uploads leaves an item still to prepare to
/// the preparation, and waits for a preparation running in this process before it ends, for at
/// most `preparationWait`; a preparation that outlasts the wait hands what it prepared to a new
/// upload job when it ends (`TransferManager.afterPreparation()`).
///
/// **Failures**. A permanent one fails the message and its items by
/// compare-and-set from `SENDING` (`TransferStore.failMessage(_:)`) and is recorded with its reason
/// (`TransferFailures`); the pass goes on with the next message. A transient one is tried again
/// inside the pass, after the wait it names or a growing back-off, a few times; so is anything a
/// step throws that nobody expected (a bug, a storage failure). Once those tries are spent, the
/// message waits and the pass goes on with the next one, so one message that keeps failing holds
/// up no other; the pass then ends with `TransferPassResult.retry(afterMs:)` and the job asks the
/// platform for its own back-off. What stays stored (the grant, the persisted offset) resumes it. A
/// message whose tries were spent in `maxStalledPasses` passes in a row, with nothing of it stored
/// further along meanwhile, fails for good (`SendFailure.retriesSpent`). A pass that only
/// prepares (`PrepareService`, iOS 26 and later) has no platform back-off: the service asks the
/// next connection, foregrounding or PIN to run it again, under the same stall limit, so an
/// unreadable pick ends in Retry rather than `PREPARING` for good.
///
/// **Downloads.** A pass of `TransferPhase.download` downloads the received items the user tapped
/// (`TappedDownloads`), one at a time (`ItemDownloader`), each with a few tries inside the pass; an
/// item whose tries were spent in `maxStalledPasses` passes in a row, with nothing more of it
/// landed meanwhile, stops and waits for another tap. What it settles is never reported to the
/// sender.
///
/// **Never dials.** A grant request goes out only on a connection that is open; the descriptor is
/// sent only while the socket is authenticated. The pass waits for the socket, for at most
/// `AppConstants.WebSocket.sendWaitForAuth`, where a text send waits too: before the descriptor,
/// and once per message in a run, when a grant request found no usable connection
/// (`UploadOutcome.waitForConnection`) and the socket is authenticated again, which asks once more
/// at once. A second such answer, or a socket still down after the wait, ends the pass with
/// `TransferPassResult.waitForConnection`, and the next connection, foregrounding or the
/// manager's watchdog reschedules it (`TransferManager`); that ending is not a stalled pass
/// (`maxStalledPasses`). Only the socket manager redials.
///
/// **The whistle lane.** A runner made for `TransferLane.whistle` reads the queue of the whistle
/// threads alone, and the main lane's runner never reads it. There is no one socket to wait for on
/// the whistle lane: the descriptor goes on the account's own link, which the send wakes, and a
/// message or a download whose account has no link up is passed over for the rest of the run
/// while the pass goes on with the other accounts' work. The link's authentication starts the
/// next pass (`WhistleTransfers`).
///
/// **One at a time, per phase.** Preparing and uploading each run under their own lock, so the
/// preparation of a new item does not wait behind a long upload. Work handed over while a pass of
/// its phase runs is taken by that pass, which goes over the queue once more before it ends
/// (`offerWork(_:)`). `cancelRunning(messageId:)` stops a pass in flight: the app lock, or a cancel
/// of the message it works on; it ends with `TransferPassResult.stopped`.
///
/// **One conversation at a time, on the whistle lane.** A run given a `conversationId` reads only
/// that conversation's messages and tapped downloads, and its phase locks are that conversation's,
/// so the runs of two whistle accounts go side by side and one account's long upload holds nothing
/// of another's; `conversationsWithWork()` names the conversations a caller starts a run for. A
/// run with none, the main lane's, reads the whole lane under the lane's locks.
///
/// **Stalled passes and the network.** A pass whose tries were spent while `networkReady` says no
/// (the whistle lane's is Tor being ready) is not counted among the `maxStalledPasses`: the
/// network, not the item, ran out, so a short offline period does not fail it.
///
/// The ids it holds are matched code unit for code unit, as Kotlin's strings are.
public final class TransferRunner: TransferPassRunning, Sendable {
  /// Tries of one step, or of one download, within one pass; then the job's own back-off.
  static let maxAttempts = 5

  /// Passes in a row that may spend a message's tries with nothing of it stored further along,
  /// before it fails.
  static let maxStalledPasses = 5

  /// The wait before trying a step again that threw what nobody expected.
  static let unexpectedRetryMs: Int64 = 1_000

  /// The longest wait inside a pass; anything longer is the job's back-off.
  static let maxBackOffMs: Int64 = 60_000

  /// How long an upload pass waits for an item a preparation of this process is still on.
  static let preparationWait: Duration = .seconds(10 * 60)

  /// Passes of each phase running in this process, and whether work was offered to them since
  /// their last read of the queue.
  private struct Counts {
    var active: [TransferPhase: Int] = [:]
    var offered: [TransferPhase: Bool] = [:]
  }

  /// The body of one pass in flight, with the message it is on, for `cancelRunning(messageId:)`.
  private struct Running {
    var task: Task<TransferPassResult, any Error>?
    var messageId = ""
    var conversationId = ""
    /// Whether a cancel reached it before its task was stored.
    var cancelled = false
  }

  private let session: any SessionUsableCheck
  let store: @Sendable () throws -> TransferStore
  private let preparer: @Sendable () throws -> ItemPreparer
  private let uploader: @Sendable () throws -> ItemUploader
  private let dispatch: @Sendable () throws -> any AttachmentDispatch
  private let webSocketRepository: @Sendable () throws -> any WebSocketRepository
  private let downloads: @Sendable () throws -> DownloadStore
  private let downloader: @Sendable () throws -> ItemDownloader
  private let tapped: TappedDownloads
  let failures: TransferFailures
  let sleep: @Sendable (Int64) async throws -> Void
  private let clock: any Clock<Duration>
  let log: NyxLog

  private let lane: TransferLane
  private let networkReady: @Sendable () -> Bool

  /// The three phase locks of one conversation's runs, or of the whole lane's when no
  /// conversation is named.
  private struct PhaseLocks: Sendable {
    let prepare = AsyncLock()
    let upload = AsyncLock()
    let download = AsyncLock()
  }

  private let tallies = OSAllocatedUnfairLock(initialState: [CodeUnitKey: PassTally]())

  /// Waits for the link of the account a chat of this lane runs on, so that a grant or a
  /// descriptor goes on a link that is up: true at once on the main lane.
  private let linkReady: @Sendable (String) async -> Bool
  /// Told each time an upload or a descriptor of this lane has used the network.
  private let usedNetwork: @Sendable () -> Void

  private let phaseLocks = OSAllocatedUnfairLock(initialState: [CodeUnitKey: PhaseLocks]())

  /// Guards the counts and the offers.
  private let state = OSAllocatedUnfairLock(initialState: Counts())

  /// Preparations announced or running in this process, and a count of the items they finished:
  /// an upload pass waits on them rather than ending with an item still to prepare.
  private let preparations = StateCell(0)
  private let prepared = StateCell<Int64>(0)

  /// The pass bodies in flight, by a token of each run.
  private let running = OSAllocatedUnfairLock(
    initialState: (nextToken: UInt64(0), runs: [UInt64: Running]()))

  /// The runner over what each pass builds on first use; each step's back-off is a real sleep.
  public convenience init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> TransferStore,
    preparer: @escaping @Sendable () throws -> ItemPreparer,
    uploader: @escaping @Sendable () throws -> ItemUploader,
    dispatch: @escaping @Sendable () throws -> any AttachmentDispatch,
    webSocketRepository: @escaping @Sendable () throws -> any WebSocketRepository,
    downloads: @escaping @Sendable () throws -> DownloadStore,
    downloader: @escaping @Sendable () throws -> ItemDownloader,
    tapped: TappedDownloads,
    failures: TransferFailures,
    lane: TransferLane = .main,
    networkReady: @escaping @Sendable () -> Bool = { true },
    linkReady: @escaping @Sendable (String) async -> Bool = { _ in true },
    usedNetwork: @escaping @Sendable () -> Void = {}
  ) {
    self.init(
      session: session, store: store, preparer: preparer, uploader: uploader, dispatch: dispatch,
      webSocketRepository: webSocketRepository, downloads: downloads, downloader: downloader,
      tapped: tapped, failures: failures,
      sleep: { try await Task.sleep(for: .milliseconds(max(0, $0))) },
      clock: ContinuousClock(), lane: lane, networkReady: networkReady, linkReady: linkReady,
      usedNetwork: usedNetwork)
  }

  /// The runner with `sleep`, the back-off between two tries, in milliseconds, and `clock`, the
  /// one the wait for a preparation runs on.
  init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> TransferStore,
    preparer: @escaping @Sendable () throws -> ItemPreparer,
    uploader: @escaping @Sendable () throws -> ItemUploader,
    dispatch: @escaping @Sendable () throws -> any AttachmentDispatch,
    webSocketRepository: @escaping @Sendable () throws -> any WebSocketRepository,
    downloads: @escaping @Sendable () throws -> DownloadStore,
    downloader: @escaping @Sendable () throws -> ItemDownloader,
    tapped: TappedDownloads,
    failures: TransferFailures,
    sleep: @escaping @Sendable (Int64) async throws -> Void,
    clock: any Clock<Duration>,
    lane: TransferLane = .main,
    networkReady: @escaping @Sendable () -> Bool = { true },
    linkReady: @escaping @Sendable (String) async -> Bool = { _ in true },
    usedNetwork: @escaping @Sendable () -> Void = {},
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.linkReady = linkReady
    self.usedNetwork = usedNetwork
    self.session = session
    self.store = store
    self.preparer = preparer
    self.uploader = uploader
    self.dispatch = dispatch
    self.webSocketRepository = webSocketRepository
    self.downloads = downloads
    self.downloader = downloader
    self.tapped = tapped
    self.failures = failures
    self.sleep = sleep
    self.clock = clock
    self.lane = lane
    self.networkReady = networkReady
    self.log = log
  }

  /// Runs one pass over the whole queue of the lane for `phases`. `onPhase` is called as each
  /// phase starts work on a message, so the job can say what it is doing.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled; what `onPhase` or the storage
  ///   throws, which the job takes for a transient failure.
  public func run(
    _ phases: Set<TransferPhase>,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void = { _ in }
  ) async throws -> TransferPassResult {
    try await run(phases, conversationId: nil, onPhase: onPhase)
  }

  /// `run(_:onPhase:)` over the messages of `conversationId` alone when it is given.
  public func run(
    _ phases: Set<TransferPhase>,
    conversationId: String?,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void = { _ in }
  ) async throws -> TransferPassResult {
    let preparing = phases.contains(.prepare)
    defer { if preparing { preparationEnded() } }
    if !session.checkSessionUsable() { return .noSession }

    // Recorded for `cancelRunning` before it starts
    let token = running.withLock { running in
      running.nextToken += 1
      running.runs[running.nextToken] = Running()
      return running.nextToken
    }
    defer { _ = running.withLock { $0.runs.removeValue(forKey: token) } }
    let body = Task {
      // A body stopped before it started runs nothing
      try Task.checkCancellation()
      // What a transfer sends is the person's own message, whatever started this pass
      return try await MailboxReach.$current.withValue(nil) {
        try await self.passes(phases, onPhase, Run(token: token, conversationId: conversationId))
      }
    }
    let cancelled = running.withLock { running in
      running.runs[token]?.task = body
      return running.runs[token]?.cancelled ?? true
    }
    if cancelled { body.cancel() }
    do {
      return try await withTaskCancellationHandler {
        try await body.value
      } onCancel: {
        body.cancel()
      }
    } catch let error as CancellationError {
      // `cancelRunning` stopped the body; this caller goes on
      if Task.isCancelled { throw error }
      return .stopped
    }
  }

  /// The conversations of this lane with work for a pass: a message to prepare, upload or send, or
  /// a download the user tapped. Empty with no usable session, and nothing is read then.
  public func conversationsWithWork() async throws -> Set<String> {
    if !session.checkSessionUsable() { return [] }
    let queued = try await store().queuedConversations(lane: lane)
    let downloading = try await downloads().downloading(lane: lane)
      .filter { tapped.contains($0.id) }.map(\.conversationId)
    return queued.union(downloading)
  }

  /// What the passes over `conversationId` have done in this process.
  public func tally(conversationId: String) -> PassTally {
    tallies.withLock { $0[CodeUnitKey(conversationId)] ?? PassTally() }
  }

  func note(_ conversationId: String, _ change: @Sendable (inout PassTally) -> Void) {
    tallies.withLock { change(&$0[CodeUnitKey(conversationId), default: PassTally()]) }
  }

  /// Whether the descriptor of a message with `items`, all uploaded, is still to be sent by a pass:
  /// not one that waits for the other side.
  private func isToSend(_ messageId: String, _ items: [AttachmentRecord]) async throws -> Bool {
    if items.isEmpty || !items.allSatisfy({ $0.isIn(.uploaded) }) { return false }
    return try await !dispatch().waitsForPeer(messageId)
  }

  /// Whether a pass over `conversationId` would reach the network now: a message with an item
  /// encrypted and not yet uploaded, one whose items are all uploaded and whose descriptor has not
  /// left, or a download the user tapped. A message still being prepared, with nothing ready to
  /// upload, has no business with the network yet, nor has one that waits for the other side.
  public func needsNetwork(conversationId: String) async throws -> Bool {
    if !session.checkSessionUsable() { return false }
    let store = try store()
    // A chat that waits for a DID of this device moves nothing: a turn for it would only stall
    if try await store.waitsForOwnDid(conversation: conversationId) { return false }
    for messageId in try await store.queue(lane: lane, conversationId: conversationId) {
      let items = try await store.items(messageId)
      if items.contains(where: { $0.isIn([.encrypted, .uploading]) }) { return true }
      if try await isToSend(messageId, items) { return true }
    }
    return try await downloads().downloading(lane: lane).contains {
      tapped.contains($0.id) && KotlinText.equals($0.conversationId, conversationId)
    }
  }

  /// Whether this lane still has something to send: an upload pass runs, or a message waits for
  /// one, in preparation or after it. One that waits for the other side does not count.
  public func hasUnsent() async -> Bool {
    if state.withLock({ $0.active[.upload, default: 0] > 0 }) { return true }
    do {
      let store = try store()
      for messageId in try await store.queue(lane: lane) {
        let items = try await store.items(messageId)
        if !items.allSatisfy({ $0.isIn(.uploaded) }) { return true }
        if try await isToSend(messageId, items) { return true }
      }
      return false
    } catch {
      log.error("Transfer queue read failed: \(errorTypeName(error))")
      return false
    }
  }

  /// Hands work of `phase` to a pass of that phase running in this process.
  ///
  /// - Returns: true when one runs and will read the queue again before it ends; false when none
  ///   runs, and the caller schedules a job.
  public func offerWork(_ phase: TransferPhase) -> Bool {
    state.withLock { state in
      if state.active[phase, default: 0] == 0 { return false }
      state.offered[phase] = true
      return true
    }
  }

  /// A preparation is about to start in this process (`PrepareService`): an upload pass waits for
  /// it.
  public func expectPreparation() {
    update(preparations) { $0 + 1 }
  }

  /// The preparation `expectPreparation()` announced did not start.
  public func preparationNotStarted() {
    preparationEnded()
  }

  /// Drops every preparation announced and not yet run, at the app lock: the lock stops the
  /// preparation, and the next PIN announces again what it starts.
  public func forgetPreparations() {
    preparations.value = 0
    update(prepared) { $0 + 1 }
  }

  /// Stops the passes in flight on `messageId`, or every pass in flight when it is nil.
  public func cancelRunning(messageId: String? = nil) {
    let tasks = running.withLock { running in
      var tasks: [Task<TransferPassResult, any Error>] = []
      for (token, run) in running.runs {
        guard messageId.map({ KotlinText.equals(run.messageId, $0) }) ?? true else { continue }
        running.runs[token]?.cancelled = true
        if let task = run.task { tasks.append(task) }
      }
      return tasks
    }
    for task in tasks { task.cancel() }
  }

  private func preparationEnded() {
    update(preparations) { max($0 - 1, 0) }
    update(prepared) { $0 + 1 }
  }

  /// What one run of `passes` carries from one read of the queue to the next. The body of one
  /// pass alone reads and writes it.
  final class Run {
    /// The token of the run in `running`.
    let token: UInt64

    /// The one conversation whose messages the run reads, or nil for the whole lane.
    let conversationId: String?

    /// Messages, and tapped items, whose tries this run spent: later reads of the queue in this
    /// run pass over them.
    var deferred: Set<CodeUnitKey> = []

    /// The longest wait one of them named, once one did: the run then ends asking for the job's
    /// back-off.
    var retryAfterMs: Int64?

    /// Messages whose grant request already found no usable connection once in this run, and was
    /// asked again at once.
    var askedAgain: Set<CodeUnitKey> = []

    init(token: UInt64, conversationId: String?) {
      self.token = token
      self.conversationId = conversationId
    }
  }

  /// Goes over the queue, again for each offer that came meanwhile.
  private func passes(
    _ phases: Set<TransferPhase>,
    _ onPhase: @escaping @Sendable (TransferPhase) async throws -> Void,
    _ run: Run
  ) async throws -> TransferPassResult {
    let counted = Array(phases)
    state.withLock { state in
      for phase in counted { state.active[phase, default: 0] += 1 }
    }
    var ended = false
    defer {
      if !ended {
        state.withLock { state in
          for phase in counted { state.active[phase, default: 0] -= 1 }
        }
      }
    }
    while true {
      state.withLock { state in
        for phase in counted { state.offered[phase] = false }
      }
      let result = try await pass(phases, onPhase, run)
      guard case .done = result else { return result.asResult }
      let again = state.withLock { state in
        if counted.contains(where: { state.offered[$0] == true }) { return true }
        for phase in counted { state.active[phase, default: 0] -= 1 }
        return false
      }
      ended = !again
      if !again { return run.retryAfterMs.map { .retry(afterMs: $0) } ?? .done }
    }
  }

  private enum PassEnd: Sendable {
    case done
    case end(TransferPassResult)

    var asResult: TransferPassResult {
      switch self {
      case .done: .done
      case .end(let result): result
      }
    }
  }

  /// One read of the queue and the work on it, under the locks of `phases`.
  private func pass(
    _ phases: Set<TransferPhase>,
    _ onPhase: @escaping @Sendable (TransferPhase) async throws -> Void,
    _ run: Run
  ) async throws -> PassEnd {
    while true {
      let preparedBefore = prepared.value
      let outcome = try await withPhaseLocks(phases, run.conversationId) {
        try await self.queuePass(phases, onPhase, run)
      }
      if case .ended(let end) = outcome { return end }
      // An item is still being prepared in this process: wait for it, unlocked, then go again.
      // Bounded, so a preparation that never ran cannot hold the job past its own limits.
      if preparations.value == 0 && prepared.value == preparedBefore { return .done }
      if try await !preparedSince(preparedBefore) { return .done }
    }
  }

  /// Whether a preparation of this process finished an item since `before`, waiting for one for
  /// at most `preparationWait`. In a continued task, the wait ticks its progress every
  /// `TransferProgress.waitTick`, as no byte moves meanwhile and the system expires a task whose
  /// progress stalls.
  private func preparedSince(_ before: Int64) async throws -> Bool {
    let changes = prepared.observe()
    let clock = clock
    let progress = TransferProgress.current
    return try await withThrowingTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await value in changes where value != before { return true }
        try Task.checkCancellation()
        return false
      }
      group.addTask {
        try await clock.sleep(for: Self.preparationWait)
        return false
      }
      if let progress {
        group.addTask {
          // Ends only with the wait, which cancels it
          while true {
            try await clock.sleep(for: TransferProgress.waitTick)
            progress.waited()
          }
        }
      }
      defer { group.cancelAll() }
      return try await group.next() ?? false
    }
  }

  private func withPhaseLocks<T: Sendable>(
    _ phases: Set<TransferPhase>, _ conversationId: String?, _ body: () async throws -> T
  ) async throws -> T {
    let locks = phaseLocks.withLock { all in
      let key = CodeUnitKey(conversationId ?? "")
      if let kept = all[key] { return kept }
      let made = PhaseLocks()
      all[key] = made
      return made
    }
    let prepareHeld = phases.contains(.prepare)
    let uploadHeld = phases.contains(.upload)
    let downloadHeld = phases.contains(.download)
    // Always in this order, so a pass of several phases never deadlocks with one of fewer
    if prepareHeld { try await locks.prepare.lock() }
    defer { if prepareHeld { locks.prepare.unlock() } }
    if uploadHeld { try await locks.upload.lock() }
    defer { if uploadHeld { locks.upload.unlock() } }
    if downloadHeld { try await locks.download.lock() }
    defer { if downloadHeld { locks.download.unlock() } }
    return try await body()
  }

  private enum QueueOutcome: Sendable {
    case ended(PassEnd)

    /// Every other message is done; one still waits for its preparation, which runs elsewhere in
    /// this process.
    case preparationPending
  }

  private func queuePass(
    _ phases: Set<TransferPhase>,
    _ onPhase: @escaping @Sendable (TransferPhase) async throws -> Void,
    _ run: Run
  ) async throws -> QueueOutcome {
    if !session.checkSessionUsable() { return .ended(.end(.noSession)) }
    let sending = phases.contains(.prepare) || phases.contains(.upload)
    var pendingPreparation = false
    var offline = false
    let queue = sending ? try await loggedRead({ try await queueOf(phases, run) }) : []
    for (messageId, messagePhases) in try await ordered(queue, phases, run) {
      // The wait between one chat's upload and the next at Maximum goes here for the chats this
      // queue holds; a chat with a mailbox has passes of its own, which `WhistleTransfers` starts
      if run.deferred.contains(CodeUnitKey(messageId)) { continue }
      // Without a connection nothing more uploads, and what waits to be read is read all the same
      let messagePhases = offline ? messagePhases.subtracting([.upload]) : messagePhases
      if messagePhases.isEmpty { continue }
      try Task.checkCancellation()
      if !session.checkSessionUsable() { return .ended(.end(.noSession)) }
      markRunning(run.token, messageId)
      let before = try await loggedRead { try await store().items(messageId) }
      if let item = before.first { markRunning(run.token, messageId, in: item.conversationId) }
      switch try await message(messageId, before, messagePhases, onPhase, run) {
      case .done: break
      case .preparationPending: pendingPreparation = true
      case .end(let result):
        // A whistle account whose link is down was woken by the request: its message waits for
        // the link's authentication, and the other accounts' work goes on
        if result == .waitForConnection, lane == .whistle {
          run.deferred.insert(CodeUnitKey(messageId))
          continue
        }
        if result == .waitForConnection, messagePhases.contains(.upload) {
          offline = true
          continue
        }
        guard case .retry(let afterMs) = result else { return .ended(.end(result)) }
        // Its tries are spent for this run: the rest of the queue goes on without it
        if try await waitsForBackOff(messageId, before, messagePhases) {
          run.deferred.insert(CodeUnitKey(messageId))
          run.retryAfterMs = max(run.retryAfterMs ?? 0, afterMs)
        }
      }
    }
    if offline { return .ended(.end(.waitForConnection)) }
    if phases.contains(.download), let end = try await downloadQueue(onPhase, run) {
      return .ended(.end(end))
    }
    let waitsForPreparation =
      pendingPreparation && !phases.contains(.prepare) && preparations.value > 0
    return waitsForPreparation ? .preparationPending : .ended(.done)
  }

  /// The order one pass works through `queue` in. A pass over the whole lane that both prepares
  /// and uploads sends what waits for no preparation first, then prepares all the rest before the
  /// first of it uploads: a picked source is read while its grant holds, and one source in several
  /// chats is read once for all of them, however long an upload takes. A pass of one conversation
  /// never holds two chats of a share and keeps the order of the queue.
  private func ordered(
    _ queue: [(String, Set<TransferPhase>)], _ phases: Set<TransferPhase>, _ run: Run
  ) async throws -> [(String, Set<TransferPhase>)] {
    if run.conversationId != nil || !phases.contains(.prepare) || !phases.contains(.upload) {
      return queue
    }
    var ready: [(String, Set<TransferPhase>)] = []
    var unprepared: [(String, Set<TransferPhase>)] = []
    for entry in queue {
      let items = try await loggedRead { try await store().items(entry.0) }
      if items.contains(where: { $0.isIn(.preparing) }) {
        unprepared.append(entry)
      } else {
        ready.append(entry)
      }
    }
    return ready + unprepared.map { ($0.0, $0.1.subtracting([.upload])) } + unprepared
  }

  /// The messages one read of the queue gives `phases`, each with the phases that work on it: the
  /// `SENDING` ones as they come, then, for a pass that prepares, the `SCHEDULED` ones, which are
  /// prepared and left as they are, since nothing of them is uploaded or sent before their time
  /// moves them to `SENDING`.
  private func queueOf(_ phases: Set<TransferPhase>, _ run: Run) async throws -> [(
    String, Set<TransferPhase>
  )] {
    let sending = try await store().queue(lane: lane, conversationId: run.conversationId)
      .map { ($0, phases) }
    if lane != .main || run.conversationId != nil || !phases.contains(.prepare) { return sending }
    return try await sending + store().scheduledQueue().map { ($0, [.prepare]) }
  }

  /// A storage read of the queue; a failure is logged with its type only, so it shows in the log,
  /// and goes on to the job.
  private func loggedRead<Value>(_ read: () async throws -> Value) async throws -> Value {
    do {
      return try await read()
    } catch let error as CancellationError {
      throw error
    } catch {
      log.error("Transfer queue read failed: \(errorTypeName(error))")
      throw error
    }
  }

  /// The download phase: every `DOWNLOADING` item the
  /// user tapped, oldest message first, each with a few tries inside the pass. An item nobody
  /// tapped is the automatic downloads'. A settled item's tap is forgotten.
  ///
  /// - Returns: how the pass ends, or nil when it goes on.
  private func downloadQueue(
    _ onPhase: @escaping @Sendable (TransferPhase) async throws -> Void, _ run: Run
  ) async throws -> TransferPassResult? {
    for item in try await downloads().downloading(lane: lane) {
      if !tapped.contains(item.id) || run.deferred.contains(CodeUnitKey(item.id)) { continue }
      if let conversationId = run.conversationId,
        !KotlinText.equals(item.conversationId, conversationId)
      {
        continue
      }
      try Task.checkCancellation()
      if !session.checkSessionUsable() { return .noSession }
      markRunning(run.token, item.messageId, in: item.conversationId)
      try await onPhase(.download)
      if !(await linkReady(item.conversationId)) {
        try Task.checkCancellation()
        if lane != .whistle { return .waitForConnection }
        run.deferred.insert(CodeUnitKey(item.id))
        continue
      }
      switch try await downloadWithRetries(item.id) {
      case nil: break
      case .retry(let afterMs)?:
        if try await downloadWaitsForBackOff(item) {
          run.deferred.insert(CodeUnitKey(item.id))
          run.retryAfterMs = max(run.retryAfterMs ?? 0, afterMs)
        }
      // As for a message: the link was woken, and the other accounts' downloads go on
      case .waitForConnection? where lane == .whistle:
        run.deferred.insert(CodeUnitKey(item.id))
      case let result?: return result
      }
    }
    return nil
  }

  /// Downloads `itemId` with a few tries: nil once it is settled or stopped, otherwise how the
  /// pass ends.
  private func downloadWithRetries(_ itemId: String) async throws -> TransferPassResult? {
    var backOff: Int64 = 0
    for tried in 1...Self.maxAttempts {
      let outcome: DownloadOutcome
      do {
        outcome = try await downloader().download(itemId)
      } catch let error as CancellationError {
        throw error
      } catch {
        // The type only: a message can name the file or the row
        log.error("Download step failed: \(errorTypeName(error))")
        outcome = .retry(afterMs: Self.unexpectedRetryMs)
      }
      switch outcome {
      case .settled, .stopped, .gone:
        if case .settled = outcome, let item = try await downloads().item(itemId) {
          note(item.conversationId) { $0.moved += 1 }
        }
        tapped.remove(itemId)
        failures.progressed(itemId)
        return nil
      // A job never dials: the next connection or foregrounding resumes it
      case .waitForConnection:
        return .waitForConnection
      case .retry(let afterMs):
        backOff = min(max(afterMs, backOff * 2), Self.maxBackOffMs)
        if tried < Self.maxAttempts { try await sleep(backOff) }
      }
    }
    return .retry(afterMs: backOff)
  }

  /// The tries of `item`, as the pass reached it, are spent. It waits for the job's back-off,
  /// unless this was the `maxStalledPasses`th pass in a row in which nothing more of it landed:
  /// then it stops, `REMOTE` again, and a tap tries once more.
  ///
  /// - Returns: true when it waits.
  private func downloadWaitsForBackOff(_ item: AttachmentRecord) async throws -> Bool {
    guard let now = try await downloads().item(item.id) else { return false }
    if now.transferredBytes != item.transferredBytes {
      failures.progressed(item.id)
      return true
    }
    // The network ran out, not the item: this pass is not one of the stalled
    if !networkReady() { return true }
    if failures.stalled(item.id) < Self.maxStalledPasses { return true }
    _ = try await downloads().transition(item.id, from: [.downloading], to: .remote)
    tapped.remove(item.id)
    failures.progressed(item.id)
    log.warning("Attachment download stopped: its tries were spent")
    return false
  }

  /// Records `messageId` as what the pass of `token` works on, for `cancelRunning(messageId:)`.
  private func markRunning(_ token: UInt64, _ messageId: String, in conversationId: String = "") {
    running.withLock {
      $0.runs[token]?.messageId = messageId
      $0.runs[token]?.conversationId = conversationId
    }
  }

  /// The conversations a pass of this process is working on a message of.
  public func runningConversations() -> Set<String> {
    running.withLock { Set($0.runs.values.map(\.conversationId).filter { !$0.isEmpty }) }
  }

  enum MessageOutcome: Sendable {
    case done
    case preparationPending
    case end(TransferPassResult)
  }

  /// The work on one message, whose items were `before` as the pass reached it: its items in
  /// order, then its descriptor. Internal for the test of a `before` that is out of date.
  func message(
    _ messageId: String,
    _ before: [AttachmentRecord],
    _ phases: Set<TransferPhase>,
    _ onPhase: @escaping @Sendable (TransferPhase) async throws -> Void,
    _ run: Run
  ) async throws -> MessageOutcome {
    var items = before
    // Only a chat on a mailbox holds an object that has to be made anew. The pass that prepares
    // makes it, so no two do; a pass that only sends leaves the message to it
    if lane == .whistle {
      if phases.contains(.prepare) {
        _ = try await store().encryptAccountBlobsAgain(messageId)
      } else if try await store().holdsAccountBlobs(messageId) {
        return .preparationPending
      }
      // Read again: the pass that prepares may have moved the items since `before` was read
      items = try await store().items(messageId)
    }
    // A message with an item that left the pipeline (failed, or never one of ours) is not ours
    // to send
    if items.isEmpty || items.contains(where: { !Self.isOutgoing($0) }) { return .done }

    if phases.contains(.prepare) {
      for index in items.indices where items[index].isIn(.preparing) {
        try await onPhase(.prepare)
        let item = items[index]
        switch try await withRetries(messageId, { try await self.prepareAttempt(item) }) {
        case .done(let prepared):
          items[index] = prepared
          update(self.prepared) { $0 + 1 }
        case .stop(let outcome):
          return outcome
        }
      }
    }
    // The note to self of an account of one device is kept here, prepared and not sent: no grant, no
    // upload, no descriptor
    if try await store().staysLocal(messageId) {
      if items.contains(where: { $0.isIn(.preparing) }) { return .preparationPending }
      _ = try await store().keepLocal(messageId)
      return .done
    }

    if !phases.contains(.upload) { return .done }

    // What is prepared uploads now, while the rest is still being prepared
    for index in items.indices where items[index].isIn([.encrypted, .uploading]) {
      try await onPhase(.upload)
      var current = items[index]
      if !(await linkReady(current.conversationId)) { return .end(.waitForConnection) }
      let step = try await withRetries(
        messageId,
        refresh: {
          guard let row = try await self.store().item(current.id) else { return false }
          current = row
          return true
        },
        { try await self.uploadAttempt(messageId, current, run) })
      switch step {
      case .done(let uploaded):
        items[index] = uploaded
        note(uploaded.conversationId) { $0.moved += 1 }
      case .stop(let outcome): return outcome
      }
    }

    if items.contains(where: { $0.isIn(.preparing) }) { return .preparationPending }
    if items.allSatisfy({ $0.isIn(.uploaded) }) {
      // Sent only on an authenticated socket: a job never dials. A socket that is
      // reconnecting authenticates within the wait, as a text send's does. A whistle thread's
      // descriptor goes on the account's own link, which the send wakes and waits on no socket of
      // the main account: with the link down the message stays queued for it.
      if lane == .main, try await !socketAuthenticated() { return .end(.waitForConnection) }
      try await onPhase(.upload)
      let conversationId = items[0].conversationId
      // A long upload can outlast the link, which closes when idle: it is brought up again first
      if !(await linkReady(conversationId)) { return .end(.waitForConnection) }
      try Task.checkCancellation()
      // Asked now: a chat that waits for a DID of this device says nothing of its files, and one
      // that got its mailbox while this pass ran names no object the account was granted
      if try await store().waitsForOwnDid(conversation: conversationId) {
        return .end(.waitForConnection)
      }
      if lane == .whistle, try await store().holdsAccountBlobs(messageId) { return .done }
      let sent = try await dispatch().dispatchUploaded(messageId)
      usedNetwork()
      if let status = sent?.status, status != .sending {
        note(conversationId) { if status == .failed { $0.failed += 1 } else { $0.moved += 1 } }
      }
    }
    return .done
  }

  private func prepareAttempt(_ item: AttachmentRecord) async throws -> Attempt {
    switch try await preparer().prepare(item) {
    case .prepared(let prepared): .success(prepared)
    case .failed(let reason): .permanent(TransferFailure(reason: reason, retryAfterSeconds: nil))
    case .retry(let afterMs): .transient(afterMs)
    }
  }

  private func uploadAttempt(_ messageId: String, _ item: AttachmentRecord, _ run: Run)
    async throws -> Attempt
  {
    let outcome = try await uploader().upload(item)
    usedNetwork()
    return switch outcome {
    case .uploaded(let uploaded): .success(uploaded)
    case .failed(let reason, let retryAfterSeconds):
      .permanent(TransferFailure(reason: reason, retryAfterSeconds: retryAfterSeconds))
    case .retry(let afterMs): .transient(afterMs)
    case .waitForConnection:
      try await askAgain(messageId, run) ? .again : .stop(.end(.waitForConnection))
    // Cancelled, deleted or failed meanwhile: nothing left to send for it
    case .gone: .stop(.done)
    }
  }

  /// A grant request of `messageId` found no usable connection: whether to ask once more at once.
  /// That is so the first time in `run`, once the socket is authenticated, after waiting for it.
  /// The connection the answer names may be the one that has just authenticated, which no event
  /// would announce again. The second time, the pass ends, so a mediator that lacks `blob/1` on a
  /// connection is judged by its connections, not by this loop. A whistle account's grant
  /// goes on its own link, not on this socket, so its message is passed over instead.
  private func askAgain(_ messageId: String, _ run: Run) async throws -> Bool {
    guard lane == .main, run.askedAgain.insert(CodeUnitKey(messageId)).inserted else {
      return false
    }
    return try await socketAuthenticated()
  }

  /// Waits for the socket to authenticate for at most `AppConstants.WebSocket.sendWaitForAuth`.
  private func socketAuthenticated() async throws -> Bool {
    try await webSocketRepository().awaitConnected(
      timeoutMs: AppConstants.WebSocket.sendWaitForAuth.wholeMilliseconds)
  }

  /// Runs one attempt of a step. Anything it throws that nobody expected, a bug or a storage
  /// failure, is a transient failure of this message only, so the rest of the queue still goes.
  func attempt(_ body: () async throws -> Attempt) async throws -> Attempt {
    do {
      return try await body()
    } catch let error as CancellationError {
      throw error
    } catch {
      // The type only: a message can name the file or the row
      log.error("Transfer step failed: \(errorTypeName(error))")
      return .transient(Self.unexpectedRetryMs)
    }
  }

  /// `messageId` spent its tries in this pass. It waits for the job's back-off, unless this was
  /// the `maxStalledPasses`th pass in a row that stored nothing of it further along than `before`:
  /// then it fails for good.
  ///
  /// - Returns: true when it waits; false when it failed.
  private func waitsForBackOff(
    _ messageId: String, _ before: [AttachmentRecord], _ phases: Set<TransferPhase>
  ) async throws -> Bool {
    if Self.progressOf(try await store().items(messageId)) != Self.progressOf(before) {
      failures.progressed(messageId)
      return true
    }
    // The network ran out, not the message: this pass is not one of the stalled. A pass that only
    // prepares uses no network, so a source it cannot read counts whatever the network does.
    if phases.contains(.upload) && !networkReady() { return true }
    if failures.stalled(messageId) < Self.maxStalledPasses { return true }
    try await fail(messageId, TransferFailure(reason: .retriesSpent, retryAfterSeconds: nil))
    return false
  }
}
