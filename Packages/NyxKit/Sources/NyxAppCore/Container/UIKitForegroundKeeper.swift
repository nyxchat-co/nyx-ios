import FeatureLock
import NyxData
import UIKit

/// `ForegroundKeeping` on `UIApplication`: the idle timer and the background task that
/// `TransferForegroundHold` takes while a backup or a transfer runs.
@MainActor
final class UIKitForegroundKeeper: ForegroundKeeping {
  /// The name the system shows in its background task diagnostics.
  static let taskName = "nyx-backup-transfer"

  nonisolated init() {}

  func setIdleTimerDisabled(_ disabled: Bool) {
    UIApplication.shared.isIdleTimerDisabled = disabled
  }

  func beginBackgroundTask(expiration: @escaping @MainActor () -> Void) -> Int? {
    let task = UIApplication.shared.beginBackgroundTask(withName: Self.taskName) {
      MainActor.assumeIsolated { expiration() }
    }
    return task == .invalid ? nil : task.rawValue
  }

  func endBackgroundTask(_ task: Int) {
    UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: task))
  }
}

/// `AppLockBackgroundTime` on `UIApplication`: the background task the app lock takes as the app
/// leaves the foreground, to send the receipts owed before the process is suspended, and the one
/// an answered group call waits for the IP question on.
@MainActor
final class UIKitAppLockBackgroundTime: AppLockBackgroundTime {
  /// The name the system shows in its background task diagnostics.
  private let taskName: String

  /// Not isolated, so `AppLockObserver.init` can take it as a default argument.
  nonisolated init(taskName: String = "nyx-app-lock") { self.taskName = taskName }

  func begin(expiration: @escaping @MainActor () -> Void) -> Int? {
    let task = UIApplication.shared.beginBackgroundTask(withName: taskName) {
      MainActor.assumeIsolated { expiration() }
    }
    return task == .invalid ? nil : task.rawValue
  }

  func end(_ token: Int) {
    UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: token))
  }
}

/// `ProtectedDataSource` on `UIApplication`: whether the device is unlocked.
@MainActor
final class UIKitProtectedData: ProtectedDataSource {
  /// Not isolated, so the container can make one off the main actor.
  nonisolated init() {}

  var isAvailable: Bool { UIApplication.shared.isProtectedDataAvailable }

  func observe(_ onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
    let center = NotificationCenter.default
    for (name, available) in [
      (UIApplication.protectedDataWillBecomeUnavailableNotification, false),
      (UIApplication.protectedDataDidBecomeAvailableNotification, true),
    ] {
      center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { onChange(available) }
      }
    }
  }
}
