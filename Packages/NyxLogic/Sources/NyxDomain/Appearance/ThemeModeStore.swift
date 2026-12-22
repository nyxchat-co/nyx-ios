import os

/// The palette the user chose, kept in the preferences under `key`.
///
/// `mode` is read when the store is made and moved by every `set`, so the first frame is drawn in
/// the right palette. It is `ThemeMode.default` until a choice is stored and for a stored value that
/// is not one of ours. When the preferences cannot be read (the Keychain is locked), the store is
/// Dark for now and reads again on the next `mode` or `observe()`, so a launch while the phone is
/// locked does not pin Dark: the choice is a look, and a screen drawn dark for a moment does no
/// harm.
public final class ThemeModeStore: Sendable {
  /// The key of the choice in the preferences, and in a backup.
  public static let key = "theme_mode"

  private let preferences: any AutoDownloadPreferences
  private let cell = StateCell<ThemeMode>(.default)
  private let unread = OSAllocatedUnfairLock(initialState: true)

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
    readStored()
  }

  /// The current choice.
  public var mode: ThemeMode {
    readStored()
    return cell.value
  }

  /// `mode`, the current value first and then each change.
  public func observe() -> AsyncStream<ThemeMode> {
    readStored()
    return cell.observe()
  }

  /// Stores `mode` and applies it.
  ///
  /// - Throws: when the preferences refuse the write; the choice does not change then.
  public func set(_ mode: ThemeMode) throws {
    try preferences.putString(Self.key, mode.rawValue)
    unread.withLock { $0 = false }
    cell.value = mode
  }

  /// The stored choice was removed (the preferences were erased, or a restore was undone).
  public func reset() {
    unread.withLock { $0 = false }
    cell.value = .default
  }

  /// Takes the stored choice into the cell until a read has worked, a `set` or a `reset` has
  /// decided the value, whichever comes first.
  private func readStored() {
    guard unread.withLock({ $0 }) else { return }
    let stored: String?
    do { stored = try preferences.getString(Self.key) } catch { return }
    unread.withLock { $0 = false }
    if let mode = stored.flatMap(ThemeMode.init(name:)) { cell.value = mode }
  }
}
