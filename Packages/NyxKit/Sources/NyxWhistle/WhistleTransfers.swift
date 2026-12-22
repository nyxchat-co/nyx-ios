import Foundation
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxTor
import os

/// Runs the transfers of the whistle threads (`docs/protocols/attachments.md`): the preparation,
/// the upload and the descriptor of an attachment message, and the download a tap started, through
/// a `TransferRunner` that reads the whistle lane's queue (`TransferLane.whistle`) alone. The port
/// of nyx-android's `WhistleTransfers`.
///
/// - **Foreground only.** A pass runs while the app is visible. When the app leaves the foreground
///   the pass in flight is cancelled (what landed is stored, and the grant and the offset resume
///   it), and the next foregrounding starts it again. No platform job, notification or background
///   work is made for a whistle item: the platform scheduler is never asked, so a whistle's
///   transfer outlives neither the foreground nor the process.
/// - **Two loops for each account.** What sends (the preparation, the upload and the descriptor)
///   and what a tap started (the download) run as passes of their own, as the main account's jobs
///   do, so a tap does not wait behind an upload that takes minutes. An account has two places on
///   the onion relay, an upload and a download, and the two loops are what use both. Each whistle
///   thread's account has its own pair, made when `TransferRunner.conversationsWithWork()` first
///   names its conversation, so one account's long upload holds nothing of another's, and an
///   account never has more than its two places at work.
/// - **When a pass runs.** On `kick()` (work arrived), on each foregrounding, and on each
///   authentication of a whistle link, which is what a descriptor, a grant or a delete that found
///   no link was waiting for: each starts the loops of the conversations that have work. One pass
///   at a time in each loop: a kick during a pass makes it go over the queue once more. A pass that
///   ended asking for a retry runs again after that wait once Tor is ready, while the app is in
///   the foreground: a timer alone would spend the passes of an upload on an offline period. A
///   message whose account has no link up is passed over by the runner, which has woken that link:
///   the pass goes on with the rest of its conversation, and the link's authentication starts the
///   next pass.
/// - **The app lock and a logout** (`stop()`) cancel the pass and hold the lane until the PIN
///   (`resume()`).
public final class WhistleTransfers: WhistleTransferDriver, Sendable {
  static let sendPhases: Set<TransferPhase> = [.prepare, .upload]
  static let downloadPhases: Set<TransferPhase> = [.download]

  static let retryAfterError: Duration = .seconds(30)
  static let minRetry: Duration = .seconds(5)
  static let maxRetry: Duration = .seconds(300)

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

  private struct State {
    var loops: [CodeUnitKey: [Loop]] = [:]
    var tasks: [Task<Void, Never>] = []
    var waking: Task<Void, Never>?
    var enabled = true
    var started = false
  }

  private let runner: @Sendable () throws -> any WhistleLanePasses
  private let session: any SessionUsableCheck
  private let visibility: any WhistleVisibility
  private let authentications: @Sendable () -> AsyncStream<Void>
  private let tor: any WhistleTor
  private let clock: any Clock<Duration>
  private let log = NyxLog(.whistles)
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The transfers of the whistle lane, woken by the authentications `control` announces.
  public convenience init(
    runner: @escaping @Sendable () throws -> any WhistleLanePasses, session: any SessionUsableCheck,
    visibility: any WhistleVisibility, control: any WhistleControl, tor: any WhistleTor
  ) {
    self.init(
      runner: runner, session: session, visibility: visibility,
      authentications: {
        let announced = control.authentications()
        return AsyncStream { continuation in
          let forwarding = Task {
            for await _ in announced { continuation.yield() }
            continuation.finish()
          }
          continuation.onTermination = { _ in forwarding.cancel() }
        }
      }, tor: tor, clock: ContinuousClock())
  }

  init(
    runner: @escaping @Sendable () throws -> any WhistleLanePasses, session: any SessionUsableCheck,
    visibility: any WhistleVisibility, authentications: @escaping @Sendable () -> AsyncStream<Void>,
    tor: any WhistleTor, clock: any Clock<Duration>
  ) {
    self.runner = runner
    self.session = session
    self.visibility = visibility
    self.authentications = authentications
    self.tor = tor
    self.clock = clock
  }

  deinit {
    let (tasks, loops) = state.withLock {
      ($0.tasks + [$0.waking].compactMap { $0 }, $0.loops.values.flatMap { $0 })
    }
    for task in tasks { task.cancel() }
    for loop in loops {
      loop.retry.withLock { $0?.cancel() }
      loop.wake.finish()
    }
  }

  var heldTasks: Int { state.withLock { $0.tasks.count + ($0.waking == nil ? 0 : 1) } }

  public func kick() {
    start()
    wakeWorking()
  }

  public func cancelRunning(messageId: String?) {
    cancelPasses(messageId: messageId)
  }

  public func stop() {
    state.withLock { $0.enabled = false }
    cancelPasses(messageId: nil)
  }

  public func resume() {
    state.withLock { $0.enabled = true }
    kick()
  }

  /// Wakes the loops of every conversation that has work, making a pair for one that has none yet.
  private func wakeWorking() {
    let task = Task { [weak self] in
      guard let self, state.withLock({ $0.enabled }), session.checkSessionUsable() else { return }
      let working: Set<String>
      do {
        working = try await runner().conversationsWithWork()
      } catch {
        if error is CancellationError { return }
        // The type only; the next kick reads the queue again
        log.error("Whistle transfers not listed: \(errorTypeName(error))")
        return
      }
      for conversationId in working {
        for loop in loopsOf(conversationId) { loop.wake.yield() }
      }
    }
    state.withLock { $0.waking = task }
  }

  /// The two loops of `conversationId`, started when first asked for.
  private func loopsOf(_ conversationId: String) -> [Loop] {
    let key = CodeUnitKey(conversationId)
    let (loops, made) = state.withLock { state -> ([Loop], Bool) in
      if let loops = state.loops[key] { return (loops, false) }
      let loops = [
        Loop(conversationId: conversationId, phases: Self.sendPhases),
        Loop(conversationId: conversationId, phases: Self.downloadPhases),
      ]
      state.loops[key] = loops
      return (loops, true)
    }
    guard made else { return loops }
    for loop in loops {
      let task = Task { [weak self, wakeUps = loop.wakeUps] in
        for await _ in wakeUps {
          guard let self, state.withLock({ $0.enabled }), visibility.isVisible() else { continue }
          await runPass(loop)
        }
      }
      state.withLock { $0.tasks.append(task) }
    }
    return loops
  }

  private func runPass(_ loop: Loop) async {
    guard session.checkSessionUsable() else { return }
    let result: TransferPassResult
    do {
      result = try await runner().run(
        loop.phases, conversationId: loop.conversationId, onPhase: { _ in })
    } catch is CancellationError {
      return
    } catch {
      // The type only; the next kick starts from what is stored
      log.error("Whistle transfer pass failed: \(errorTypeName(error))")
      result = .retry(afterMs: Self.retryAfterError.wholeMilliseconds)
    }
    guard case .retry(let afterMs) = result else { return }
    let wait = min(max(.milliseconds(afterMs), Self.minRetry), Self.maxRetry)
    let waiting = Task { [clock, tor, wake = loop.wake] in
      try? await clock.sleep(for: wait)
      if Task.isCancelled { return }
      // Not before Tor is ready: a retry that ran while it was not would spend the item's passes on
      // the outage
      for await status in tor.statusUpdates() where status == .ready {
        wake.yield()
        return
      }
    }
    // One wait at a time: a pass that ends asking again replaces the one before
    loop.retry.withLock { retry in
      retry?.cancel()
      retry = waiting
    }
  }

  /// Starts the events that wake the loops, once.
  private func start() {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started
    }
    guard first else { return }
    let starts = visibility.starts
    let authentications = authentications()
    let stops = visibility.stops
    let tasks = [
      Task { [weak self] in for await _ in starts { self?.wakeWorking() } },
      Task { [weak self] in for await _ in authentications { self?.wakeWorking() } },
      Task { [weak self] in for await _ in stops { self?.cancelPasses(messageId: nil) } },
    ]
    state.withLock { $0.tasks.append(contentsOf: tasks) }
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
