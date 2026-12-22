import NyxDomain
import NyxFoundation
import os

/// What one run of a transfer job came to, and so what the job tells its platform. The raw value
/// is the Kotlin name.
public enum TransferJobOutcome: String, Sendable, Hashable, CaseIterable {
  /// No usable session: the job touched nothing and ends; the next PIN reschedules.
  case noSession = "NO_SESSION"

  /// Nothing left: the job ends.
  case done = "DONE"

  /// A transient failure: the platform runs the job again after its back-off.
  case retry = "RETRY"

  /// A grant or a descriptor waits for a socket: the job ends, and the next connection or
  /// foregrounding reschedules.
  case waiting = "WAITING"

  /// The platform refused the background time: the job ends, and the next foregrounding
  /// reschedules.
  case foregroundRefused = "FOREGROUND_REFUSED"

  /// The app lock or a cancel stopped it.
  case stopped = "STOPPED"
}

/// The platform refused the time a transfer job runs in: what the `startForeground` of
/// `TransferJob.run(_:startForeground:)` throws then, Android's
/// `ForegroundServiceStartNotAllowedException`. iOS gives no background time
/// (`UIApplication.beginBackgroundTask` hands back `.invalid`) to an app that has none left.
public struct TransferForegroundRefused: Error, Sendable, Hashable {
  public init() {}
}

/// What a transfer job runs its pass on: `TransferRunner`, or a test's fake.
protocol TransferPassRunning: Sendable {
  func run(
    _ phases: Set<TransferPhase>,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferPassResult

  /// The preparation the manager announced will not run.
  func preparationNotStarted()
}

/// What a transfer job reads of the stored queue: `TransferStore`, or a test's fake.
protocol TransferWorkReading: Sendable {
  func unfinished() async throws -> TransferStore.UnfinishedWork?
}

extension TransferStore: TransferWorkReading {}

/// What a transfer job tells the transfer layer when it ends: `TransferManager`, or a test's fake.
protocol TransferJobHandOff: Sendable {
  func rescheduleLater()
  func rescheduleOnNextEvent()
  func afterPreparation() async throws
}

/// What runs a transfer job: `TransferJob`, or a test's fake.
protocol TransferJobRunning: Sendable {
  func run(
    _ phases: Set<TransferPhase>,
    startForeground: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferJobOutcome
}

/// The body every transfer job shares (`docs/protocols/attachments.md`, "On the device"):
/// `TransferWorker`, `UserTransferJobService` (an upload or a download) and `PrepareService`.
///
/// It checks `sessionUsable` first, before it builds anything that reaches storage: the runner,
/// the manager and the store are built on first use, so a job the system starts in a process with
/// no session builds none of them (but the runner, for a job with a preparation, to withdraw its
/// announcement) and ends (`TransferJobOutcome.noSession`), and the next PIN reschedules what is
/// left (`TransferManager.rescheduleAfterPin()`). Its background time is asked for next, through
/// `startForeground`, the seam where the platform can refuse it (`TransferForegroundRefused`): the
/// job then checkpoints, runs no pass, and the manager reschedules at the next foregrounding (a
/// `PrepareService` withdraws its own announcement). Only then does the pass run.
///
/// A pass that only prepared (`PrepareService`) hands what it prepared to the upload when it ends
/// (`TransferManager.afterPreparation()`), unless the session ended or the pass was stopped.
///
/// An upload pass that ends done or backing off with an item still uploadable re-arms the upload
/// (`rearmUpload(_:)`): nothing else would run it again before the next send.
public final class TransferJob: TransferJobRunning, Sendable {
  private let session: any SessionUsableCheck
  private let runner: @Sendable () throws -> any TransferPassRunning
  private let manager: @Sendable () throws -> any TransferJobHandOff
  private let store: @Sendable () throws -> any TransferWorkReading
  private let log: NyxLog

  /// The job over the runner, the manager and the store, each built when the job first needs it.
  public convenience init(
    session: any SessionUsableCheck,
    runner: @escaping @Sendable () throws -> TransferRunner,
    manager: @escaping @Sendable () throws -> TransferManager,
    store: @escaping @Sendable () throws -> TransferStore
  ) {
    self.init(
      session: session, runner: { try runner() }, manager: { try manager() },
      store: { try store() }, log: NyxLog(.attachments))
  }

  /// The job over `runner`, `manager` and `store` as protocols, for tests.
  init(
    session: any SessionUsableCheck,
    runner: @escaping @Sendable () throws -> any TransferPassRunning,
    manager: @escaping @Sendable () throws -> any TransferJobHandOff,
    store: @escaping @Sendable () throws -> any TransferWorkReading,
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.session = session
    self.runner = runner
    self.manager = manager
    self.store = store
    self.log = log
  }

  /// Runs the `phases` of the queue. `startForeground` asks for the job's background time and says
  /// what it does for the first phase before the pass, and again whenever the pass moves to
  /// another phase.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled; what building the manager throws
  ///   at a refused start or a wait for a socket; what `startForeground` throws other than
  ///   `TransferForegroundRefused` before the pass.
  public func run(
    _ phases: Set<TransferPhase>,
    startForeground: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferJobOutcome {
    if !session.checkSessionUsable() {
      withdrawPreparation(phases)
      return .noSession
    }

    guard let first = TransferPhase.allCases.first(where: { phases.contains($0) }) else {
      return .done
    }
    do {
      try await startForeground(first)
    } catch is TransferForegroundRefused {
      log.warning("Transfer job refused its background time")
      try manager().rescheduleLater()
      return .foregroundRefused
    }

    let shown = OSAllocatedUnfairLock(initialState: first)
    let result: TransferPassResult
    do {
      result = try await runner().run(phases) { phase in
        let changed = shown.withLock { shown in
          defer { shown = phase }
          return shown != phase
        }
        if changed { try await startForeground(phase) }
      }
    } catch let error as CancellationError {
      throw error
    } catch {
      // A bug or a storage failure; the next run starts from what is stored. The type only
      log.error("Transfer pass failed: \(errorTypeName(error))")
      result = .retry(afterMs: 0)
    }
    let prepared = phases == [.prepare] && result != .noSession && result != .stopped
    if prepared { try await handOffUpload() }
    if phases.contains(.upload), result == .done || result.isRetry {
      try await rearmUpload(result)
    }
    switch result {
    case .noSession: return .noSession
    case .done: return .done
    case .retry: return .retry
    case .stopped: return .stopped
    case .waitForConnection:
      try manager().rescheduleLater()
      return .waiting
    }
  }

  /// An upload pass ended done or backing off with an item still uploadable: nothing else re-arms
  /// it, so the next authenticated connection or foregrounding reschedules it. Without this the
  /// item sat until a new send, after a pass that failed early and a platform back-off that ended
  /// in seconds. A retry arms the events only (`TransferManager.rescheduleOnNextEvent()`): the
  /// platform's back-off stays the delay between such passes. A descriptor that a done pass left
  /// unsent waits for its recipient's session, a payment token or the socket, and whichever comes
  /// sends it: another pass would only find the same.
  private func rearmUpload(_ result: TransferPassResult) async throws {
    // A lock between the pass and here already stopped the transfers: arming now would outlive
    // the stop
    if !session.checkSessionUsable() { return }
    let uploadable: Bool
    do {
      let work = try await store().unfinished()
      uploadable = work?.uploadable == true && (result.isRetry || work?.itemsLeft == true)
    } catch let error as CancellationError {
      throw error
    } catch {
      // The type only; the item stays stored and the next send or PIN asks again
      log.error("Upload left-over not read after the pass: \(errorTypeName(error))")
      return
    }
    log.debug("Upload pass ended: \(result), uploadable left: \(uploadable)")
    if !uploadable { return }
    // A retry is run again by the platform after its back-off; the watchdog would cut that short
    if result.isRetry {
      try manager().rescheduleOnNextEvent()
    } else {
      try manager().rescheduleLater()
    }
  }

  /// A job with a preparation phase that ends for want of a session: the preparation the manager
  /// announced (`TransferRunner.expectPreparation()`) will not run, and an upload pass would wait
  /// up to ten minutes for it.
  private func withdrawPreparation(_ phases: Set<TransferPhase>) {
    guard phases.contains(.prepare) else { return }
    do {
      try runner().preparationNotStarted()
    } catch {
      // The type only; no session, so the runner cannot be built either
      log.error("Preparation not withdrawn: \(errorTypeName(error))")
    }
  }

  /// What the preparation left goes to the upload; a failure to hand it over is logged, and the
  /// next PIN or send asks again.
  private func handOffUpload() async throws {
    do {
      try await manager().afterPreparation()
    } catch let error as CancellationError {
      throw error
    } catch {
      // The type only
      log.error("Upload not handed over after the preparation: \(errorTypeName(error))")
    }
  }
}

extension TransferPassResult {
  /// Whether the pass ended backing off.
  fileprivate var isRetry: Bool {
    if case .retry = self { true } else { false }
  }
}
