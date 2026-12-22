import Foundation
import UIKit

/// Background time for the presence check's erase: the system keeps the process running while the
/// phone is locked again or the app leaves the screen, for as long as it allows. Nothing here
/// logs.
enum PresenceBackgroundHold {
  /// Asks for the time and returns what gives it back. Both go through the main queue in the order
  /// they were called, where the system wants them, and neither waits for the other, so a main
  /// thread that waits on the erase cannot deadlock it.
  static func begin() -> @Sendable () -> Void {
    let identifier = MainActorBox(UIBackgroundTaskIdentifier.invalid)
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        identifier.value = UIApplication.shared.beginBackgroundTask(withName: "nyx.sync") {
          // The time is up: the system ends the app unless the task ends here
          let ended = identifier.value
          identifier.value = .invalid
          UIApplication.shared.endBackgroundTask(ended)
        }
      }
    }
    return {
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          let ended = identifier.value
          identifier.value = .invalid
          if ended != .invalid { UIApplication.shared.endBackgroundTask(ended) }
        }
      }
    }
  }
}

/// A value read and written only on the main actor, handed across by a closure that is `Sendable`.
private final class MainActorBox<Value>: @unchecked Sendable {
  var value: Value
  init(_ value: Value) { self.value = value }
}
