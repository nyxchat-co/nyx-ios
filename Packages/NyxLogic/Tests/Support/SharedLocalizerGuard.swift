import Foundation

/// Takes turns for the tests that set the app's language through `Localizer.shared` or the app
/// group's defaults, which every test of one process shares.
///
/// `swift test` links the test targets of NyxLogic into one process and Swift Testing runs their
/// tests in parallel, so two such tests would write `language_code` over each other and read the
/// other's pick back. Each wraps its body in `exclusive(_:)`, which also lets it restore the
/// value it found before the next one starts. Under `xcodebuild test` every test target is a
/// process of its own, where the guard costs nothing.
public enum SharedLocalizerGuard {
  private static let lock = NSLock()

  /// Runs `body` while no other `exclusive` body of the process runs.
  public static func exclusive<Result>(_ body: () throws -> Result) rethrows -> Result {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}
