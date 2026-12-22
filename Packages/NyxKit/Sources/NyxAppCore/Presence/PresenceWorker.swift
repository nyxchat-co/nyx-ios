import BackgroundTasks
import Foundation
import NyxDomain
import os

/// The launch handler of `SystemPresenceScheduler.wakeTaskIdentifier`: a look at the clocks, and the
/// erase when the deadline has passed. The look hands the system the next wake-up itself. The task
/// is told it ended only when the erase has, or when the system takes its time back.
public final class PresenceWorker: Sendable {
  private let check: PresenceCheck

  init(check: PresenceCheck) {
    self.check = check
  }

  public func handle(_ task: BGProcessingTask) {
    let box = TaskBox(task)
    // The task ends once, whichever comes first: the look or the system's expiry
    task.expirationHandler = { box.complete(success: false) }
    run { box.complete(success: $0) }
  }

  /// The look, and then `finish(true)`; the erase it started, or the one it found running, is done
  /// by then. The erase holds its own background time, so it also goes on past an expiry.
  @discardableResult
  func run(finish: @escaping @Sendable (Bool) -> Void) -> Task<Void, Never> {
    Task { [check] in
      await check.checkAndErase()
      finish(true)
    }
  }
}

/// A task that is told it ended only once. `@unchecked Sendable`: the BackgroundTasks framework
/// takes a task's completion from any thread.
private final class TaskBox: @unchecked Sendable {
  private let task: BGProcessingTask
  private let completed = OSAllocatedUnfairLock(initialState: false)

  init(_ task: BGProcessingTask) { self.task = task }

  func complete(success: Bool) {
    let first = completed.withLock { done -> Bool in
      defer { done = true }
      return !done
    }
    if first { task.setTaskCompleted(success: success) }
  }
}
