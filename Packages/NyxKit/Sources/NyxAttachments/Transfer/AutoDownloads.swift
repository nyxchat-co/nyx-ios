import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// What automatic downloads wait on (`docs/protocols/attachments.md`, "On the device"): the app in
/// the foreground, and a network. Each value is Android's `StateFlow`: read now, or observed from
/// its current value on.
public protocol DownloadConditions: Sendable {
  /// True while the app is in the foreground.
  var foreground: Bool { get }

  /// `foreground`, the current value first and then each change, until the reader is cancelled.
  func observeForeground() -> AsyncStream<Bool>

  /// The network a download would run on now.
  var network: DownloadNetwork { get }

  /// `network`, the current value first and then each change, until the reader is cancelled.
  func observeNetwork() -> AsyncStream<DownloadNetwork>
}

/// The automatic downloads (`docs/protocols/attachments.md`, "On the device"): the received
/// items that download with no tap.
///
/// - **What comes in.** `enqueue(_:)` takes the id of a message whose descriptor was just stored,
///   and only records it: the inbound handler that calls it returns at once. Each of its
///   items is then decided once by `AutoDownloadPolicy`: downloaded now, held until the network
///   allows it, or left to a tap. A download that was started and did not finish, in this process
///   or in one that died (`resumeAfterPin()`), is resumed with no new decision and no new count, on
///   the network its rule allows: an item held to unmetered networks waits for one, any other goes
///   on over whatever network there is.
/// - **When.** In this process, never in a background task, two items at a time, and only while
///   the app is in the foreground, has a network (`DownloadConditions`) and a usable session. When
///   the app leaves the foreground or the network goes, what runs is cancelled, keeping what landed
///   in its `.part`, and resumes on the next foregrounding or network. A descriptor stored while
///   the app is in the background, over a socket still open (decision B), therefore starts nothing
///   until the app is back. A download held to unmetered networks is cancelled the same way once
///   the network is no longer one, and goes on at the next unmetered network.
/// - **The lock** (`stop()`, from the app lock's cleanup) cancels them, and nothing starts again
///   until the next PIN (`resumeAfterPin()`).
/// - **Never dials.** A download whose grant finds no socket waits, and is tried again on the next
///   authenticated connection or the next foregrounding.
/// - **Tapped items** belong to the download job (`TappedDownloads`); these leave them alone.
/// - **Whistle threads**: nothing in one is ever chosen here. An organisation's image
///   downloads only when the source taps it, so its descriptor is never decided, and one left
///   `DOWNLOADING` by a tap in a process that died goes back to `REMOTE`, for another tap, rather
///   than resuming on its own.
/// - **Stopped items** (`leaveToTap(_:)`, from the control on the ring): the download running on
///   one is cancelled, keeping what landed, and the item is left to a tap, decided no more.
///
/// What is waiting lives in this process: a process that dies forgets which stored messages it was
/// to look at, and the downloads it started are resumed after the next PIN. The ids it holds are
/// local ids and message ids, kept in memory only, and matched code unit for code unit.
///
/// The work runs in tasks of its own from the first `enqueue(_:)` or `resumeAfterPin()` until this
/// object is released, which cancels them, as Android's run in the socket's scope.
public final class AutoDownloads: Sendable {
  /// Automatic downloads at a time.
  static let concurrency = 2

  /// Tries of one item within one round.
  static let maxAttempts = 3

  /// The wait before trying again after what nobody expected.
  static let unexpectedRetryMs: Int64 = 1_000

  /// The longest wait between two tries.
  static let maxBackOffMs: Int64 = 60_000

  private let engine: Engine

  /// The automatic downloads, asking again on each connection `webSocketRepository` authenticates.
  public convenience init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> DownloadStore,
    downloader: @escaping @Sendable () throws -> ItemDownloader,
    policy: AutoDownloadPolicy,
    tapped: TappedDownloads,
    conditions: any DownloadConditions,
    webSocketRepository: any WebSocketRepository
  ) {
    self.init(
      session: session, store: store, downloader: downloader, policy: policy, tapped: tapped,
      conditions: conditions,
      // Each new authenticated connection
      connections: { newConnections(webSocketRepository.observeIsConnected()) },
      sleep: { try await Task.sleep(for: .milliseconds(max(0, $0))) },
      log: NyxLog(.attachments))
  }

  /// The automatic downloads with `connections`, a stream made at the start of each round, and
  /// `sleep`, the wait between two tries of an item, in milliseconds.
  init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> DownloadStore,
    downloader: @escaping @Sendable () throws -> ItemDownloader,
    policy: AutoDownloadPolicy,
    tapped: TappedDownloads,
    conditions: any DownloadConditions,
    connections: @escaping @Sendable () -> AsyncStream<Void>,
    sleep: @escaping @Sendable (Int64) async throws -> Void,
    log: NyxLog
  ) {
    engine = Engine(
      session: session, store: store, downloader: downloader, policy: policy, tapped: tapped,
      conditions: conditions, connections: connections, sleep: sleep, log: log)
  }

  deinit {
    engine.shutDown()
  }

  /// `messageId`'s descriptor was stored: its items are decided once the conditions allow. Only
  /// records it.
  public func enqueue(_ messageId: String) {
    engine.enqueue(messageId)
  }

  /// After a PIN: what the app lock stopped starts again, and every download a process left
  /// unfinished is resumed, except the ones the user tapped, which the download job resumes.
  ///
  /// - Throws: what the store throws; nothing starts again then.
  public func resumeAfterPin() async throws {
    try await engine.resumeAfterPin()
  }

  /// The level was lowered: what waited for a DID of this device is looked at again, with what
  /// was left until a new connection. Nothing starts while the app is locked.
  public func retryWaiting() {
    engine.retryWaiting()
  }

  /// The app lock: every download in flight is cancelled, and nothing starts until
  /// `resumeAfterPin()`.
  public func stop() {
    engine.stop()
  }

  /// The user stopped `itemId`'s download: the download running on it here, if any, is
  /// cancelled with what landed kept in its `.part`, and the item is left to a tap from now on,
  /// whatever the policy would decide for it. The row itself is the caller's to move.
  public func leaveToTap(_ itemId: String) {
    engine.leaveToTap(itemId)
  }

  /// Whether nothing is left to do until something changes, for tests, which wait for it where
  /// Android runs the downloads with `runCurrent()`: the latest conditions are acted on, and a
  /// round that runs has looked for work since the last change and found nothing to start. A
  /// download in flight may be waiting on its GET.
  var isIdle: Bool { engine.isIdle }

  /// How many items are downloading now, for tests.
  var runningCount: Int { engine.runningCount }
}

extension AutoDownloads {
  /// Ids in the order they were first added, each once, matched code unit for code unit: Kotlin's
  /// `LinkedHashSet<String>`.
  fileprivate struct OrderedIds {
    private(set) var ids: [String] = []
    private var keys: Set<CodeUnitKey> = []

    mutating func insert(_ id: String) {
      if keys.insert(CodeUnitKey(id)).inserted { ids.append(id) }
    }

    mutating func remove(_ id: String) {
      guard keys.remove(CodeUnitKey(id)) != nil else { return }
      ids.removeAll { KotlinText.equals($0, id) }
    }
  }

  /// An item claimed to start; `unmeteredOnly` when its rule holds it to unmetered networks.
  fileprivate struct Claimed {
    let itemId: String
    let unmeteredOnly: Bool
  }

  /// The state and the work of the automatic downloads, which their tasks hold, so that releasing
  /// `AutoDownloads` cancels them rather than they keeping it alive.
  fileprivate final class Engine: Sendable {
    private struct State {
      /// Stored messages whose items are still to decide or to finish, oldest first.
      var pending = OrderedIds()
      /// Items left `DOWNLOADING` before the last PIN, to resume with no new decision, on a
      /// network their rule allows.
      var resumable = OrderedIds()
      /// Items left to a tap in this process, by the policy or by the user stopping them; they are
      /// neither decided nor resumed again.
      var leftToTap: Set<CodeUnitKey> = []
      /// Items waiting for a connection, or whose tries were spent: left until the next connection
      /// or round.
      var stalled: Set<CodeUnitKey> = []
      /// Items downloading now.
      var running: Set<CodeUnitKey> = []
      /// The task downloading each running item, for `leaveToTap(_:)` to cancel.
      var jobs: [CodeUnitKey: Task<Void, Never>] = [:]
      /// The downloads holding one of the `concurrency` slots.
      var slotsInUse = 0
      /// The task that follows the conditions, from the first wake on.
      var follow: Task<Void, Never>?
      var shutDown = false
      /// What the follower last acted on: true once it started a round, false once it ended one.
      var handledRunnable: Bool?
      /// Whether a round runs.
      var roundAlive = false
      /// The `work` value the round waits to change, while it waits.
      var parkedAt: Int64?
      /// The network the round's watcher last passed on.
      var roundNetwork: DownloadNetwork?
    }

    private let session: any SessionUsableCheck
    private let store: @Sendable () throws -> DownloadStore
    private let downloader: @Sendable () throws -> ItemDownloader
    private let policy: AutoDownloadPolicy
    private let tapped: TappedDownloads
    private let conditions: any DownloadConditions
    private let connections: @Sendable () -> AsyncStream<Void>
    private let sleep: @Sendable (Int64) async throws -> Void
    private let log: NyxLog

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// False from the app lock to the next PIN.
    private let enabled = StateCell(true)
    /// Moves whenever there may be something new to start.
    private let work = StateCell<Int64>(0)

    init(
      session: any SessionUsableCheck,
      store: @escaping @Sendable () throws -> DownloadStore,
      downloader: @escaping @Sendable () throws -> ItemDownloader,
      policy: AutoDownloadPolicy,
      tapped: TappedDownloads,
      conditions: any DownloadConditions,
      connections: @escaping @Sendable () -> AsyncStream<Void>,
      sleep: @escaping @Sendable (Int64) async throws -> Void,
      log: NyxLog
    ) {
      self.session = session
      self.store = store
      self.downloader = downloader
      self.policy = policy
      self.tapped = tapped
      self.conditions = conditions
      self.connections = connections
      self.sleep = sleep
      self.log = log
    }

    func enqueue(_ messageId: String) {
      state.withLock { $0.pending.insert(messageId) }
      wake()
    }

    func resumeAfterPin() async throws {
      let tapped = tapped
      // Every lane's: a whistle thread's item a process left DOWNLOADING goes back to a tap
      let unfinished = try await store().downloading(lane: nil).map(\.id).filter {
        !tapped.contains($0)
      }
      state.withLock { state in
        for itemId in unfinished { state.resumable.insert(itemId) }
        state.stalled.removeAll()
      }
      enabled.value = true
      wake()
    }

    func retryWaiting() {
      state.withLock { $0.stalled.removeAll() }
      wake()
    }

    func stop() {
      enabled.value = false
    }

    func leaveToTap(_ itemId: String) {
      let job = state.withLock { state in
        state.leftToTap.insert(CodeUnitKey(itemId))
        return state.jobs[CodeUnitKey(itemId)]
      }
      job?.cancel()
    }

    /// Ends every task: the follower, and with it the round and its downloads.
    func shutDown() {
      let follow = state.withLock { state in
        state.shutDown = true
        return state.follow
      }
      follow?.cancel()
    }

    var isIdle: Bool {
      let runnable = isRunnable
      let network = conditions.network
      let work = work.value
      return state.withLock { state in
        guard state.follow != nil else { return true }
        guard state.handledRunnable == runnable else { return false }
        guard runnable else { return !state.roundAlive }
        return state.roundAlive && state.parkedAt == work && state.roundNetwork == network
      }
    }

    var runningCount: Int { state.withLock { $0.running.count } }

    private var isRunnable: Bool {
      conditions.foreground && enabled.value && conditions.network != .none
    }

    private func wake() {
      bumpWork()
      let start = state.withLock { state in
        guard state.follow == nil, !state.shutDown else { return false }
        state.follow = Task { await self.follow() }
        return true
      }
      _ = start
    }

    /// `work.update { it + 1 }`, in one step.
    private func bumpWork() {
      while true {
        let current = work.value
        if work.compareAndSet(expected: current, newValue: current &+ 1) { return }
      }
    }

    /// Runs a round while the app is in the foreground, on a network, between a PIN and the lock.
    /// A change to false cancels the round, and with it every download in flight, and waits for it
    /// to end before the next one starts, as Kotlin's `collectLatest` does.
    private func follow() async {
      let (changes, change) = AsyncStream.makeStream(
        of: Void.self, bufferingPolicy: .bufferingNewest(1))
      let watchers = [
        Task { for await _ in conditions.observeForeground() { change.yield() } },
        Task { for await _ in conditions.observeNetwork() { change.yield() } },
        Task { for await _ in enabled.observe() { change.yield() } },
      ]
      var round: Task<Void, Never>?
      for await _ in changes {
        let runnable = isRunnable
        if runnable == state.withLock({ $0.handledRunnable }) { continue }
        if let round {
          round.cancel()
          await round.value
        }
        round = nil
        if runnable {
          round = state.withLock { state in
            state.stalled.removeAll()
            state.roundAlive = true
            state.parkedAt = nil
            state.roundNetwork = nil
            state.handledRunnable = true
            return Task {
              await self.round()
              self.state.withLock { $0.roundAlive = false }
            }
          }
        } else {
          state.withLock { $0.handledRunnable = false }
        }
      }
      // Cancelled: everything that runs ends with it
      for watcher in watchers { watcher.cancel() }
      if let round {
        round.cancel()
        await round.value
      }
    }

    /// Starts what can start, `concurrency` at a time, until it is cancelled; then cancels what it
    /// started and waits for it to end.
    private func round() async {
      // A new connection, or a network of another kind, can let something waiting go
      let connections = connections()
      let watchers = [
        Task {
          for await _ in connections {
            self.state.withLock { $0.stalled.removeAll() }
            self.bumpWork()
          }
        },
        Task {
          for await network in self.conditions.observeNetwork() {
            self.bumpWork()
            self.state.withLock { $0.roundNetwork = network }
          }
        },
      ]

      while !Task.isCancelled {
        let seen = work.value
        if state.withLock({ $0.slotsInUse >= AutoDownloads.concurrency }) {
          await waitForWork(after: seen)
          continue
        }
        let next: Claimed?
        do {
          next = try await self.next()
        } catch is CancellationError {
          break
        } catch {
          // A storage failure: wait for the next change rather than spin. The type only.
          log.error("Automatic download not chosen: \(errorTypeName(error))")
          next = nil
        }
        guard let next else {
          await waitForWork(after: seen)
          continue
        }
        start(next)
      }

      for watcher in watchers { watcher.cancel() }
      let jobs = state.withLock { Array($0.jobs.values) }
      for job in jobs { job.cancel() }
      for job in jobs { await job.value }
      for watcher in watchers { await watcher.value }
    }

    /// Starts `claimed`'s download in a slot; it is on record before it runs, so a stop that comes
    /// at once still finds it.
    private func start(_ claimed: Claimed) {
      let key = CodeUnitKey(claimed.itemId)
      state.withLock { state in
        state.slotsInUse += 1
        state.jobs[key] = Task {
          if claimed.unmeteredOnly {
            await self.downloadWhileUnmetered(claimed.itemId)
          } else {
            await self.download(claimed.itemId)
          }
          self.state.withLock { state in
            state.running.remove(key)
            state.jobs[key] = nil
            state.slotsInUse -= 1
          }
          self.bumpWork()
        }
      }
    }

    /// Waits until `work` moves past `seen`, or the round is cancelled.
    private func waitForWork(after seen: Int64) async {
      state.withLock { $0.parkedAt = seen }
      for await value in work.observe() where value != seen { break }
      state.withLock { $0.parkedAt = nil }
    }

    /// Downloads `itemId` while the network is unmetered: once it is not, the download is
    /// cancelled, keeping what landed, and the item waits for the next unmetered network.
    private func downloadWhileUnmetered(_ itemId: String) async {
      let conditions = conditions
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await self.download(itemId) }
        group.addTask {
          for await network in conditions.observeNetwork() where network != .unmetered { return }
        }
        // The first to end, the download or the watch, ends the other
        await group.next()
        group.cancelAll()
      }
    }

    /// The next item to start, claimed as running, or nil when nothing can start now.
    private func next() async throws -> Claimed? {
      if !session.checkSessionUsable() { return nil }
      let store = try store()
      let network = conditions.network

      for itemId in state.withLock({ $0.resumable.ids }) {
        try Task.checkCancellation()
        let item = try await store.item(itemId)
        guard let item, item.isIn(.downloading), !tapped.contains(itemId), !isLeftToTap(itemId)
        else {
          state.withLock { $0.resumable.remove(itemId) }
          continue
        }
        let origin = try await store.origin(item.messageId)
        if origin?.lane == .whistle {
          // Only a tap downloads in a whistle thread: the one that started it is gone with its
          // process
          _ = try await store.transition(itemId, from: [.downloading], to: .remote)
          state.withLock { $0.resumable.remove(itemId) }
          continue
        }
        let unmeteredOnly = try await unmeteredOnly(item, origin)
        if unmeteredOnly && network != .unmetered { continue }
        if claim(itemId) { return Claimed(itemId: itemId, unmeteredOnly: unmeteredOnly) }
      }

      for messageId in state.withLock({ $0.pending.ids }) {
        try Task.checkCancellation()
        let origin = try await store.origin(messageId)
        // A chat that waits for a DID of this device is looked at again: a lowered level ends that
        var open = origin?.waits == true
        // A whistle thread's items wait for a tap, whatever their state
        if let origin, origin.lane != .whistle {
          for item in try await store.items(messageId) {
            // A tapped item is the download job's; one left to a tap waits for one
            if tapped.contains(item.id) || isLeftToTap(item.id) { continue }
            if item.isIn(.downloading) {
              // Started before: no new decision and no new count, on a network its rule allows
              open = true
              let unmeteredOnly = try await unmeteredOnly(item, origin)
              if unmeteredOnly && network != .unmetered { continue }
              if claim(item.id) { return Claimed(itemId: item.id, unmeteredOnly: unmeteredOnly) }
            } else if item.isIn(.remote) {
              let decision: AutoDownloadDecision
              if let kind = Self.kindOf(item) {
                decision = try await policy.decide(
                  origin.conversationType, kind, item.paddedSize, network, origin.senderDid)
              } else {
                decision = .tap
              }
              switch decision {
              case .download:
                open = true
                if try await store.transition(item.id, from: [.remote], to: .downloading),
                  claim(item.id)
                {
                  return Claimed(
                    itemId: item.id, unmeteredOnly: try await unmeteredOnly(item, origin))
                }
              case .wait:
                open = true
              case .tap:
                _ = state.withLock { $0.leftToTap.insert(CodeUnitKey(item.id)) }
              }
            }
          }
        }
        if !open { state.withLock { $0.pending.remove(messageId) } }
      }
      return nil
    }

    /// Whether `item`'s rule holds it to unmetered networks, whatever started it. One whose
    /// message or kind is unknown is not held: its download finds that out and ends.
    private func unmeteredOnly(_ item: AttachmentRecord, _ origin: DownloadStore.Origin?)
      async throws -> Bool
    {
      guard let kind = Self.kindOf(item), let origin else { return false }
      return try await policy.rule(origin.conversationType, kind, item.paddedSize) == .unmeteredOnly
    }

    /// The item's kind, by its Kotlin name, code unit for code unit; nil for one this build does
    /// not know.
    private static func kindOf(_ item: AttachmentRecord) -> AttachmentKind? {
      AttachmentKind.allCases.first { KotlinText.equals($0.rawValue, item.kind) }
    }

    private func isLeftToTap(_ itemId: String) -> Bool {
      state.withLock { $0.leftToTap.contains(CodeUnitKey(itemId)) }
    }

    /// Marks `itemId` running, unless it runs or is stalled already.
    private func claim(_ itemId: String) -> Bool {
      let key = CodeUnitKey(itemId)
      return state.withLock { state in
        if state.running.contains(key) || state.stalled.contains(key) { return false }
        state.running.insert(key)
        return true
      }
    }

    /// One item, with a few tries inside the round; then it waits for the next connection or
    /// round. Cancelled, it ends at once, with what landed kept.
    private func download(_ itemId: String) async {
      let key = CodeUnitKey(itemId)
      var backOff: Int64 = 0
      tries: for tried in 1...AutoDownloads.maxAttempts {
        let outcome: DownloadOutcome
        do {
          outcome = try await downloader().download(itemId)
        } catch is CancellationError {
          return
        } catch {
          // A bug or a storage failure; the next try starts from what is stored. The type only.
          log.error("Automatic download failed: \(errorTypeName(error))")
          outcome = .retry(afterMs: AutoDownloads.unexpectedRetryMs)
        }
        switch outcome {
        case .settled, .gone:
          state.withLock { $0.resumable.remove(itemId) }
          return
        // Refused for good: `REMOTE` again, and left to a tap rather than decided again
        case .stopped:
          state.withLock { state in
            state.resumable.remove(itemId)
            state.leftToTap.insert(key)
          }
          return
        case .waitForConnection:
          break tries
        case .retry(let afterMs):
          backOff = min(max(afterMs, backOff * 2), AutoDownloads.maxBackOffMs)
          if tried == AutoDownloads.maxAttempts { break tries }
          do {
            try await sleep(backOff)
          } catch {
            return
          }
        }
      }
      _ = state.withLock { $0.stalled.insert(key) }
    }
  }
}
