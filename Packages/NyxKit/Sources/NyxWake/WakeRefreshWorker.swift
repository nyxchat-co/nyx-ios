import BackgroundTasks
import Foundation
import NyxFoundation
import os

/// The closed app's `BGAppRefreshTask`: the system runs it when it likes, typically tens of minutes
/// to hours apart, for about 30 s. Its name says nothing of what it is for.
public struct WakeRefreshScheduler: Sendable {
  public static let taskIdentifier = "com.nyx.nyxchat.check"

  public init() {}

  /// Asks the system for the next run, replacing the request it holds. A refusal (refresh off in
  /// Settings, a simulator) leaves the app with the checks of its own launches.
  public func schedule(after delay: Duration = AppConstants.Mailbox.wakeRefreshInterval) {
    let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: Double(delay.wholeSeconds))
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
    try? BGTaskScheduler.shared.submit(request)
  }

  public func cancel() {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
  }
}

/// The launch handler of `WakeRefreshScheduler.taskIdentifier`: it asks for the next run first, then
/// runs one `WakeLogPass`, which must finish inside the task's time, Tor start included. When Tor is
/// not ready the pass ends without a notification. `settle` returns once the notifications the pass
/// handed over are posted, so the task is not told it ended before they are.
public final class WakeRefreshWorker: Sendable {
  private let pass: WakeLogPass
  private let scheduler: WakeRefreshScheduler
  private let store: WakeTagStore
  private let settle: @Sendable () async -> Void

  public init(
    pass: WakeLogPass, scheduler: WakeRefreshScheduler, store: WakeTagStore,
    settle: @escaping @Sendable () async -> Void
  ) {
    self.pass = pass
    self.scheduler = scheduler
    self.store = store
    self.settle = settle
  }

  public func handle(_ task: BGAppRefreshTask) {
    let box = TaskBox(task)
    // A store that cannot be read yet may hold mailboxes, so it asks again too
    if store.stored()?.slots.isEmpty != true { scheduler.schedule() }
    let work = run { box.complete(success: $0) }
    task.expirationHandler = {
      work.cancel()
      box.complete(success: false)
    }
  }

  /// One pass, and then `finish` with whether it finished.
  @discardableResult
  func run(finish: @escaping @Sendable (Bool) -> Void) -> Task<Void, Never> {
    Task { [pass, settle] in
      let done = await pass.run()
      await settle()
      finish(done)
    }
  }
}

/// A task that is told it ended only once. `@unchecked Sendable`: the BackgroundTasks framework
/// takes a task's completion from any thread.
private final class TaskBox: @unchecked Sendable {
  private let task: BGAppRefreshTask
  private let completed = OSAllocatedUnfairLock(initialState: false)

  init(_ task: BGAppRefreshTask) { self.task = task }

  func complete(success: Bool) {
    let first = completed.withLock { done -> Bool in
      defer { done = true }
      return !done
    }
    if first { task.setTaskCompleted(success: success) }
  }
}
