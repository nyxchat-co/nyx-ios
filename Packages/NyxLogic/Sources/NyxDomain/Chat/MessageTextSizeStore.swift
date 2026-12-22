import os

/// The message text size the user chose, kept in the preferences by its name under `key`:
/// nyx-android's `MessageTextSizeStore`. A missing or unknown value reads as
/// `MessageTextSize.default`.
///
/// Read when the store is made and moved by every `set`. When the preferences cannot be read (the
/// Keychain is locked), the store holds the default for now and reads again on the next `size`.
public final class MessageTextSizeStore: Sendable {
  public static let key = "message_text_size"

  private let preferences: any AutoDownloadPreferences
  private let cell = StateCell<MessageTextSize>(.default)
  private let unread = OSAllocatedUnfairLock(initialState: true)

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
    readStored()
  }

  /// The current size.
  public var size: MessageTextSize {
    readStored()
    return cell.value
  }

  /// Stores `size` and applies it.
  ///
  /// - Throws: when the preferences refuse the write; the size does not change then.
  public func set(_ size: MessageTextSize) throws {
    try preferences.putString(Self.key, size.rawValue)
    unread.withLock { $0 = false }
    cell.value = size
  }

  /// The stored size was removed (the preferences were erased).
  public func reset() {
    unread.withLock { $0 = false }
    cell.value = .default
  }

  private func readStored() {
    guard unread.withLock({ $0 }) else { return }
    let stored: String?
    do { stored = try preferences.getString(Self.key) } catch { return }
    unread.withLock { $0 = false }
    if let size = stored.flatMap(MessageTextSize.init(name:)) { cell.value = size }
  }
}
