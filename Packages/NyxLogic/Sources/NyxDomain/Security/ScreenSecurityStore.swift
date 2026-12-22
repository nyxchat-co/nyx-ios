import os

/// Whether the app hides itself in the app switcher and from screen recordings, kept in the
/// preferences under `key` as `true` or `false`: nyx-android's `ScreenSecurityStore`. On until the
/// user turns it off, for a missing entry and for one that is neither.
///
/// Read when the store is made and moved by every `set`, so the first frame is drawn under the
/// right protection. When the preferences cannot be read (the Keychain is locked), the store holds
/// "on" for now and reads again on the next `isEnabled` or `observe()`: a protection that cannot
/// be read fails closed.
public final class ScreenSecurityStore: Sendable {
  public static let key = "screen_security_enabled"

  private let preferences: any AutoDownloadPreferences
  private let cell = StateCell<Bool>(true)
  private let unread = OSAllocatedUnfairLock(initialState: true)

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
    readStored()
  }

  /// The current choice.
  public var isEnabled: Bool {
    readStored()
    return cell.value
  }

  /// `isEnabled`, the current value first and then each change.
  public func observe() -> AsyncStream<Bool> {
    readStored()
    return cell.observe()
  }

  /// Stores `enabled` and applies it.
  ///
  /// - Throws: when the preferences refuse the write; the choice does not change then.
  public func set(_ enabled: Bool) throws {
    try preferences.putString(Self.key, enabled ? "true" : "false")
    unread.withLock { $0 = false }
    cell.value = enabled
  }

  /// The stored choice was removed (the preferences were erased).
  public func reset() {
    unread.withLock { $0 = false }
    cell.value = true
  }

  private func readStored() {
    guard unread.withLock({ $0 }) else { return }
    let stored: String?
    do { stored = try preferences.getString(Self.key) } catch { return }
    unread.withLock { $0 = false }
    if stored == "false" { cell.value = false }
  }
}
