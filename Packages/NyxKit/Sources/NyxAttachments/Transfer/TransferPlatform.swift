import BackgroundTasks
import Foundation
import NyxDomain
import UIKit
import os

// The operating system's APIs the transfer jobs run on, each behind a small protocol so the
// scheduler, the worker and the services are tested with fakes: the task scheduler
// (`BGTaskScheduler`), the background tasks it launches (`BGProcessingTask`,
// `BGContinuedProcessingTask`) and background task time (`UIApplication.beginBackgroundTask`).
// No request, task or grant carries a message, an item or a conversation: each pass reads
// its queue from SQLCipher.

/// A request to the system's task scheduler. It carries its fixed identifier and nothing of the
/// queue.
enum TransferTaskRequest: Sendable, Hashable {
  /// A `BGProcessingTaskRequest` that needs a network, run no earlier than `earliestBegin`, or
  /// whenever the system chooses with none: the queued work, WorkManager's own queue.
  case queued(identifier: String, earliestBegin: Date?)

  /// A `BGContinuedProcessingTaskRequest` the user started, shown under `title` with no subtitle:
  /// a user-initiated data transfer job.
  case continued(identifier: String, title: String)
}

/// The system's task scheduler: `BGTaskScheduler.shared`, or a test's fake.
protocol TransferTaskSubmitting: Sendable {
  /// Submits `request`.
  ///
  /// - Throws: the scheduler's refusal: an identifier the app does not register, too many
  ///   requests pending, or a continued task outside the foreground.
  func submit(_ request: TransferTaskRequest) throws

  /// Cancels the request pending under `identifier`, if there is one.
  func cancel(_ identifier: String)

  /// Whether a launch handler is registered under `identifier`. The system raises an exception
  /// no code can catch when a request is submitted under an identifier with none.
  func isRegistered(_ identifier: String) -> Bool
}

extension TransferTaskSubmitting {
  func isRegistered(_ identifier: String) -> Bool { true }
}

/// The identifiers `BGTaskScheduler.register` accepted, so a request is submitted only under one
/// that has its launch handler.
public enum RegisteredTransferTasks {
  private static let identifiers = OSAllocatedUnfairLock(initialState: Set<String>())

  /// Registers `launchHandler` under `identifier` and remembers it when the system accepts it.
  ///
  /// - Returns: whether the system accepted the registration.
  @discardableResult
  public static func register(
    _ identifier: String, launchHandler: @escaping @Sendable (BGTask) -> Void
  ) -> Bool {
    let accepted = BGTaskScheduler.shared.register(
      forTaskWithIdentifier: identifier, using: nil, launchHandler: launchHandler)
    if accepted { identifiers.withLock { _ = $0.insert(identifier) } }
    return accepted
  }

  static func contains(_ identifier: String) -> Bool {
    identifiers.withLock { $0.contains(identifier) }
  }
}

/// The background task time one run holds, until it ends it or the time runs out.
final class BackgroundTimeGrant: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: (id: 0, ended: false))

  init(id: Int = 0) {
    state.withLock { $0.id = id }
  }

  /// The system's identifier of the grant.
  var id: Int {
    get { state.withLock { $0.id } }
    set { state.withLock { $0.id = newValue } }
  }

  /// Marks the grant ended.
  ///
  /// - Returns: true the first time, when the caller is the one to end it.
  func markEnded() -> Bool {
    state.withLock { state in
      defer { state.ended = true }
      return !state.ended
    }
  }
}

/// Background task time: `UIApplication`'s, or a test's fake.
protocol BackgroundTimeGranting: Sendable {
  /// Asks for background task time; `onExpiry` runs when the time is up, and the grant ends
  /// right after it.
  ///
  /// - Returns: the grant, or nil when the system gives none.
  func begin(onExpiry: @escaping @Sendable () -> Void) async -> BackgroundTimeGrant?

  /// Ends `grant`, unless its time ran out already.
  func end(_ grant: BackgroundTimeGrant) async
}

/// A background task the system launched for the transfers: a `BGProcessingTask`, a
/// `BGContinuedProcessingTask`, or a test's fake.
protocol TransferBackgroundTask: Sendable {
  /// The identifier it was submitted under.
  var identifier: String { get }

  /// Sets what runs when the system is about to end the task.
  func onExpiry(_ handler: @escaping @Sendable () -> Void)

  /// Shows the task under `title`, with none of its progress done yet, where the system shows the
  /// task at all: a continued task does; a processing task shows nothing.
  func show(title: String)

  /// Shows `completedUnits` of `TransferProgress.units` done, where the system shows the task's
  /// progress: a continued task does; a processing task shows nothing.
  func show(completedUnits: Int64)

  /// Tells the system the task ended; `success` false asks it for nothing more, and the caller
  /// schedules what is left.
  func complete(success: Bool)
}

/// The progress a continued task shows of its run (`docs/protocols/attachments.md`, "On the
/// device"): the share of the bytes of the items the run reached that have moved, in `units`. The
/// system expires a continued task whose progress stalls, so the uploader and the downloader report
/// each chunk they store. A share shows nothing of the queue's size, an item's name or its kind; it
/// falls back when the run reaches another item. A pass reports to the progress of the task it runs
/// in (`current`), which its own tasks inherit; a pass with none, the worker's or the
/// preparation's, reports nothing.
///
/// **The wait for a preparation.** An upload pass that waits for a transcode under
/// `PrepareService` (up to `TransferRunner.preparationWait`) moves no byte, so it reports a tick
/// every `waitTick` (`waited()`): each moves the units done on by `waitStep`, within a first slice
/// of `waitSlice` units that the waits share, so the task is never seen as stalled. Shown is that
/// slice's waited part plus the bytes' share of the rest: `waited + moved × (units − waited) /
/// size`, which is the bytes' share alone until a wait ticks, and which never goes back as either
/// grows. Once the slice is spent, which takes 25 minutes of waiting in one run, a tick shows the
/// same units again.
final class TransferProgress: Sendable {
  /// The progress of the run this task belongs to, when a continued task shows it.
  @TaskLocal static var current: TransferProgress?

  /// The units the share is counted in.
  static let units: Int64 = 10_000

  /// How often a wait for a preparation reports a tick.
  static let waitTick: Duration = .seconds(5)

  /// The units each tick moves the progress on by.
  static let waitStep: Int64 = 2

  /// The first units the ticks may fill, a twentieth of the whole.
  static let waitSlice: Int64 = 600

  private struct Item {
    var moved: Int64
    var size: Int64
  }

  private struct State {
    var items: [CodeUnitKey: Item] = [:]
    var waited: Int64 = 0

    /// The units done: the waited part, then the bytes' share of the rest.
    var done: Int64 {
      let moved = items.values.reduce(Int64(0)) { $0 + $1.moved }
      let size = items.values.reduce(Int64(0)) { $0 + $1.size }
      guard size > 0 else { return waited }
      return waited + moved * (TransferProgress.units - waited) / size
    }
  }

  private let shown: @Sendable (Int64) -> Void
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The progress shown through `shown`, which takes the units done.
  init(shown: @escaping @Sendable (_ completedUnits: Int64) -> Void) {
    self.shown = shown
  }

  /// `moved` bytes of the `size` of item `itemId` have moved: stored by the host, or landed in the
  /// item's part.
  func moved(_ itemId: String, _ moved: Int64, of size: Int64) {
    guard size > 0 else { return }
    let done = state.withLock { state in
      state.items[CodeUnitKey(itemId)] = Item(moved: min(max(moved, 0), size), size: size)
      return state.done
    }
    shown(done)
  }

  /// One more `waitTick` of a wait for a preparation passed.
  func waited() {
    let done = state.withLock { state in
      state.waited = min(state.waited + Self.waitStep, Self.waitSlice)
      return state.done
    }
    shown(done)
  }
}

/// What `SystemTransferTasks` throws for a continued task below iOS 26, which has none.
struct ContinuedTasksUnavailable: Error, Sendable {}

/// What `SystemTransferTasks` throws for a request whose identifier has no launch handler.
struct TaskNotRegistered: Error, Sendable {}

/// `TransferTaskSubmitting` over `BGTaskScheduler.shared`.
struct SystemTransferTasks: TransferTaskSubmitting {
  func isRegistered(_ identifier: String) -> Bool {
    RegisteredTransferTasks.contains(identifier)
  }

  func submit(_ request: TransferTaskRequest) throws {
    switch request {
    case .queued(let identifier, _), .continued(let identifier, _):
      guard isRegistered(identifier) else { throw TaskNotRegistered() }
    }
    switch request {
    case .queued(let identifier, let earliestBegin):
      let task = BGProcessingTaskRequest(identifier: identifier)
      task.requiresNetworkConnectivity = true
      task.earliestBeginDate = earliestBegin
      try BGTaskScheduler.shared.submit(task)
    case .continued(let identifier, let title):
      guard #available(iOS 26, *) else { throw ContinuedTasksUnavailable() }
      let task = BGContinuedProcessingTaskRequest(
        identifier: identifier, title: title, subtitle: "")
      // Waits for room rather than failing, as a user-initiated job waits for its network
      task.strategy = .queue
      try BGTaskScheduler.shared.submit(task)
    }
  }

  func cancel(_ identifier: String) {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
  }
}

/// `BackgroundTimeGranting` over `UIApplication.shared`, on the main actor, under a fixed name
/// that says nothing of the queue.
struct ApplicationBackgroundTime: BackgroundTimeGranting {
  let name: String

  func begin(onExpiry: @escaping @Sendable () -> Void) async -> BackgroundTimeGrant? {
    let grant = BackgroundTimeGrant()
    let name = name
    return await MainActor.run {
      let identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
        onExpiry()
        // The time is up: the task ends here, or the system ends the app
        if grant.markEnded() {
          UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: grant.id))
        }
      }
      guard identifier != .invalid else { return nil }
      grant.id = identifier.rawValue
      return grant
    }
  }

  func end(_ grant: BackgroundTimeGrant) async {
    await MainActor.run {
      if grant.markEnded() {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: grant.id))
      }
    }
  }
}

/// `TransferBackgroundTask` over a `BGProcessingTask`, which shows nothing.
///
/// `@unchecked Sendable`: the BackgroundTasks framework takes the task's expiration handler and
/// its completion from any thread.
final class ProcessingTransferTask: TransferBackgroundTask, @unchecked Sendable {
  private let task: BGProcessingTask

  init(_ task: BGProcessingTask) {
    self.task = task
  }

  var identifier: String { task.identifier }

  func onExpiry(_ handler: @escaping @Sendable () -> Void) {
    task.expirationHandler = handler
  }

  func show(title: String) {}

  func show(completedUnits: Int64) {}

  func complete(success: Bool) {
    task.setTaskCompleted(success: success)
  }
}

/// `TransferBackgroundTask` over a `BGContinuedProcessingTask`, which the system shows with its
/// title and progress.
///
/// `@unchecked Sendable`: the BackgroundTasks framework takes the task's expiration handler, its
/// title, its progress and its completion from any thread.
@available(iOS 26, *)
final class ContinuedTransferTask: TransferBackgroundTask, @unchecked Sendable {
  private let task: BGContinuedProcessingTask

  init(_ task: BGContinuedProcessingTask) {
    self.task = task
  }

  var identifier: String { task.identifier }

  func onExpiry(_ handler: @escaping @Sendable () -> Void) {
    task.expirationHandler = handler
  }

  func show(title: String) {
    task.updateTitle(title, subtitle: "")
    // A share in units of no size: nothing of the queue's size is shown
    task.progress.totalUnitCount = TransferProgress.units
    task.progress.completedUnitCount = 0
  }

  func show(completedUnits: Int64) {
    task.progress.completedUnitCount = completedUnits
  }

  func complete(success: Bool) {
    task.setTaskCompleted(success: success)
  }
}
