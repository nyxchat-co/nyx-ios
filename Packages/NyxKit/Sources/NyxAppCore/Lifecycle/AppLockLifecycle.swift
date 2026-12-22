import FeatureLock
import Foundation
import NyxFoundation
import NyxNetwork

/// The app lock's lifecycle over a `ProcessLifecycle`: the app's is `ApplicationProcessLifecycle`,
/// the one owner of `UIApplication`'s foreground and background notifications, which reports on
/// the main thread. Android's `ProcessLifecycleOwner` `ON_START` and `ON_STOP`.
///
/// The observers of those notifications run in the order they were added, so the observer the
/// app lock adds first decides whether a return to the foreground locks before the socket's
/// liveness monitor, added after it, acts on the same return (`AppContainer.startProcess()`).
struct ProcessAppLockLifecycle: AppLockLifecycleSource {
  let lifecycle: any ProcessLifecycle

  func observe(_ onEvent: @escaping @MainActor @Sendable (AppLockLifecycleEvent) -> Void) {
    lifecycle.observe { inForeground in
      MainActor.assumeIsolated {
        onEvent(inForeground ? .foreground : .background)
      }
    }
  }
}

/// `AppLockBackgroundStore` in a file of the app's own `Library/Application Support`: the wall time
/// of the last trip to the background, as seconds since 1970, so the next process reads what this
/// one left (`AppLockObserver.backgroundedBeforeLaunch`).
///
/// The file has the protection `completeUntilFirstUserAuthentication`, the class of Android's
/// app-private storage, and is excluded from backups, so a restored install starts with no trip
/// left behind. A file that cannot be read, as before the device's first unlock, or that holds
/// anything but a time, throws, which the observer counts as a trip long past: failing closed.
/// Writes and removals that fail are dropped, as the store's port does not throw; the next
/// trip writes again.
final class FileAppLockBackgroundStore: AppLockBackgroundStore {
  static let fileName = "app_lock_backgrounded_at"

  /// What `load()` throws for a record it cannot read as a time.
  struct UnreadableRecord: Error {}

  private let url: URL

  init(directory: URL) {
    self.url = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
  }

  private var fileManager: FileManager { .default }

  func save(_ wall: Date) {
    let text = String(wall.timeIntervalSince1970)
    do {
      try fileManager.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      try url.excludeFromBackup()
    } catch {
      // Dropped: the port does not throw, and the next trip to the background writes again.
    }
  }

  func load() throws -> Date? {
    guard fileManager.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
    let data = try Data(contentsOf: url)
    guard let text = String(data: data, encoding: .utf8), let seconds = Double(text),
      seconds.isFinite
    else { throw UnreadableRecord() }
    return Date(timeIntervalSince1970: seconds)
  }

  func clear() {
    try? fileManager.removeItem(at: url)
  }
}
