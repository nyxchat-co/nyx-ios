import NyxDomain
import NyxFoundation
import os

/// What `PrepareService` asks of the runner: `TransferRunner`, or a test's fake.
protocol PreparationControl: Sendable {
  func preparationNotStarted()
}

extension TransferRunner: PreparationControl {}

/// Preparation on iOS 26 and later (`docs/protocols/attachments.md`, "On the device"): the port of
/// nyx-android's `PrepareService`, the foreground service of API 34 and later. Preparing an item
/// the user picked, re-encoding a photo, transcoding a video and encrypting either, runs in this
/// process in background task time, so it goes on for a while once the user leaves the app. A
/// transcode runs here and never in an upload task. Nothing is shown: iOS shows no notification for
/// background task time.
///
/// The app starts it while visible, when the user sends; a start carries nothing. Each start runs
/// one prepare pass over the transfer queue, after the one before it, and the background time ends
/// once the last pass ends. A send that lands while a pass prepares is taken by that pass
/// (`TransferRunner.offerWork(_:)`) rather than starting another. The app lock stops it
/// (`TransferManager`). When the system ends the background time, its own passes stop, and the
/// next connection or foregrounding reschedules what they left
/// (`TransferManager.rescheduleLater()`). The upload and the tapped downloads go on: each holds
/// the time of its own continued task. That expiry comes soon after the app leaves the
/// foreground, where Android's `onTimeout` comes only at the daily limit of a foreground service,
/// and there stops every pass of the runner.
///
/// What it runs is built on first use, so a start in a process with no session builds nothing that
/// holds a key: the job checks the session first and ends.
public final class PrepareService: Sendable {
  /// The wait before a pass that ended wanting another try runs again.
  static let rerunDelay: Duration = .seconds(2)

  private struct State {
    /// The passes started and not ended.
    var passes = 0
    var nextPass = 0
    /// The background time the passes share.
    var grant: BackgroundTimeGrant?
  }

  private let transferJob: @Sendable () throws -> any TransferJobRunning
  private let transferRunner: @Sendable () throws -> any PreparationControl
  private let manager: @Sendable () throws -> any TransferJobHandOff
  private let time: any BackgroundTimeGranting
  private let visible: @Sendable () -> Bool
  private let clock: any Clock<Duration>
  private let log: NyxLog

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let runs = JobRuns()

  /// The preparation over the transfer job, the runner and the manager, each built on first use,
  /// started only while `visibility` reads the app visible.
  public convenience init(
    transferJob: @escaping @Sendable () throws -> TransferJob,
    transferRunner: @escaping @Sendable () throws -> TransferRunner,
    manager: @escaping @Sendable () throws -> TransferManager,
    visibility: any AppVisibility
  ) {
    self.init(
      transferJob: { try transferJob() }, transferRunner: { try transferRunner() },
      manager: { try manager() }, time: ApplicationBackgroundTime(name: "Attachment preparation"),
      visible: { visibility.isVisible() })
  }

  /// The preparation over the system's APIs as seams, for tests.
  init(
    transferJob: @escaping @Sendable () throws -> any TransferJobRunning,
    transferRunner: @escaping @Sendable () throws -> any PreparationControl,
    manager: @escaping @Sendable () throws -> any TransferJobHandOff,
    time: any BackgroundTimeGranting,
    visible: @escaping @Sendable () -> Bool,
    clock: any Clock<Duration> = ContinuousClock(),
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.transferJob = transferJob
    self.transferRunner = transferRunner
    self.manager = manager
    self.time = time
    self.visible = visible
    self.clock = clock
    self.log = log
  }

  /// Starts a prepare pass.
  ///
  /// - Returns: false when it was refused, because the app is not in the foreground.
  public func start() -> Bool {
    guard visible() else { return false }
    let key = state.withLock { state in
      state.passes += 1
      state.nextPass += 1
      return String(state.nextPass)
    }
    runs.start(
      key,
      skipped: {
        // Ends whether or not the start was stopped: the time must not outlive the passes
        Task {
          self.notStarted()
          await self.passEnded()
        }
      },
      {
        await self.pass()
        await self.passEnded()
      })
    return true
  }

  /// Stops every pass: the app lock.
  public func stop() {
    runs.stopAll()
  }

  /// One prepare pass, once the background time is held.
  private func pass() async {
    guard await holdTime() else {
      // No background time left: Android's ForegroundServiceStartNotAllowedException
      log.warning("Preparation refused its background time")
      notStarted()
      // What it announced is not prepared, and the upload pass that waited for it ends: the next
      // connection or foregrounding runs the pass again
      rescheduleLater()
      return
    }
    do {
      // The service has no platform back-off, so a pass that ends wanting another try is run again
      // here, after `rerunDelay`, as many times as the runner counts a stall before it fails the
      // message (`maxStalledPasses`, `retriesSpent`): an unreadable pick does not show Preparing
      // until the next connections and foregroundings have counted the rest. A pass still
      // wanting a try after those is run again by the next connection, foregrounding or PIN.
      var outcome = try await transferJob().run([.prepare]) { _ in }
      var reruns = 1
      while outcome == .retry && reruns < TransferRunner.maxStalledPasses {
        try await clock.sleep(for: Self.rerunDelay)
        outcome = try await transferJob().run([.prepare]) { _ in }
        reruns += 1
      }
      if outcome == .retry { rescheduleLater() }
    } catch is CancellationError {
      // Stopped: what is stored resumes it
    } catch {
      // The type only
      log.error("Preparation failed: \(errorTypeName(error))")
    }
  }

  /// Holds the background time the passes share, asking for it when none is held.
  ///
  /// - Returns: false when the system gives none.
  private func holdTime() async -> Bool {
    if state.withLock({ $0.grant != nil }) { return true }
    guard let grant = await time.begin(onExpiry: { self.timedOut() }) else { return false }
    let spare = state.withLock { state -> BackgroundTimeGrant? in
      guard state.grant == nil else { return grant }
      state.grant = grant
      return nil
    }
    // Another pass asked at the same moment, and holds its own
    if let spare { await time.end(spare) }
    return true
  }

  /// The announced preparation of a pass that did not run.
  private func notStarted() {
    do {
      try transferRunner().preparationNotStarted()
    } catch {
      log.error("Preparation not released: \(errorTypeName(error))")
    }
  }

  /// Asks the manager to run what is left at the next connection or foregrounding.
  private func rescheduleLater() {
    do {
      try manager().rescheduleLater()
    } catch {
      log.error("Preparation not rescheduled: \(errorTypeName(error))")
    }
  }

  /// A pass ended: the last one ends the background time.
  private func passEnded() async {
    let grant = state.withLock { state -> BackgroundTimeGrant? in
      state.passes = max(state.passes - 1, 0)
      guard state.passes == 0 else { return nil }
      defer { state.grant = nil }
      return state.grant
    }
    if let grant { await time.end(grant) }
  }

  /// The background time ran out: this service's passes stop at once, and the next connection or
  /// foregrounding reschedules what they left. The runner's other passes, the upload's and the
  /// download's, hold time of their own and go on.
  private func timedOut() {
    log.warning("Preparation ran out of background time")
    state.withLock { $0.grant = nil }
    stop()
    rescheduleLater()
  }
}
