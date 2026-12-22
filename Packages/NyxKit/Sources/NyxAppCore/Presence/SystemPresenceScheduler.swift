import BackgroundTasks
import Foundation
import NyxDomain
import NyxL10n
import UserNotifications
import os

/// `PresenceScheduler` on the system: one local notification per reminder stage, each with its own
/// identifier and the default alert sound so every stage alerts, and one `BGProcessingTask` for the
/// next look at the clocks. The notification says only to unlock the app. There is no exact alarm
/// on iOS: the notifications are the system's own and arrive with the app not running, and the task
/// is the system's to run when it chooses; the launch and the return to the foreground look at the
/// clocks too. Nothing here logs.
struct SystemPresenceScheduler: PresenceScheduler {
  /// The wake-up task's identifier, which says nothing of what it does.
  static let wakeTaskIdentifier = "com.nyx.nyxchat.refresh"

  static let threadIdentifier = "nyx.reminder"

  static func notificationIdentifier(stage: Int) -> String { "nyx.reminder.\(stage)" }

  private static let stages = [1, 2, 3]

  /// Runs what it is given one after the other, in the order given. The notification centre's calls
  /// are asynchronous, so a `cancel` that followed an `apply` could otherwise finish before it and
  /// leave reminders of a check that is off.
  private final class Serial: Sendable {
    private let last = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    func run(_ work: @escaping @Sendable () async -> Void) {
      last.withLock { last in
        let before = last
        last = Task {
          await before?.value
          await work()
        }
      }
    }
  }

  private let serial = Serial()

  func apply(_ plan: PresencePlan) {
    serial.run {
      let center = UNUserNotificationCenter.current()
      center.removePendingNotificationRequests(
        withIdentifiers: Self.stages.map(Self.notificationIdentifier(stage:)))
      let shown = Set(await center.deliveredNotifications().map(\.request.identifier))
      // Whatever of an earlier plan is in Notification Centre goes, except a stage that is out and
      // still true, and a stage that fired while the app was not running and is due now, which is
      // not alerted a second time
      var remove: [String] = []
      for stage in Self.stages where !plan.shownStages.contains(stage) {
        let identifier = Self.notificationIdentifier(stage: stage)
        let due = plan.reminders.first { $0.stage == stage }?.delayMs ?? 1
        if due <= 0 && shown.contains(identifier) { continue }
        remove.append(identifier)
      }
      center.removeDeliveredNotifications(withIdentifiers: remove)
      for reminder in plan.reminders {
        let identifier = Self.notificationIdentifier(stage: reminder.stage)
        if reminder.delayMs <= 0 && shown.contains(identifier) { continue }
        try? await center.add(Self.request(identifier: identifier, delayMs: reminder.delayMs))
      }
      let task = BGProcessingTaskRequest(identifier: Self.wakeTaskIdentifier)
      task.requiresNetworkConnectivity = false
      task.requiresExternalPower = false
      task.earliestBeginDate = Date(timeIntervalSinceNow: Double(plan.wakeAfterMs) / 1_000)
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.wakeTaskIdentifier)
      try? BGTaskScheduler.shared.submit(task)
    }
  }

  func cancel() {
    serial.run {
      let identifiers = Self.stages.map(Self.notificationIdentifier(stage:))
      let center = UNUserNotificationCenter.current()
      center.removePendingNotificationRequests(withIdentifiers: identifiers)
      center.removeDeliveredNotifications(withIdentifiers: identifiers)
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.wakeTaskIdentifier)
    }
  }

  static func request(identifier: String, delayMs: Int64) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = L10n.string(.presenceNotificationTitle)
    content.body = L10n.string(.presenceNotificationText)
    content.sound = .default
    content.threadIdentifier = threadIdentifier
    content.interruptionLevel = .active
    let seconds = max(1, Double(delayMs) / 1_000)
    return UNNotificationRequest(
      identifier: identifier, content: content,
      trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false))
  }
}
