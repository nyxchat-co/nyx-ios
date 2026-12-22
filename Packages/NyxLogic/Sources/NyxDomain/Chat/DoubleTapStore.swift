import os

/// What a double tap on a bubble does, kept in the preferences: nyx-android's `DoubleTapStore`. The
/// action is stored by its name under `kindKey` and the emoji under `emojiKey`. A missing or unknown
/// action reads as the default's, and an emoji outside `ReactionRules.quickEmoji` as the heart.
///
/// Read when the store is made and moved by every `set`. When the preferences cannot be read (the
/// Keychain is locked), the store holds the default for now and reads again on the next `choice`.
public final class DoubleTapStore: Sendable {
  public static let kindKey = "double_tap_kind"
  public static let emojiKey = "double_tap_emoji"

  private let preferences: any AutoDownloadPreferences
  private let cell = StateCell<DoubleTapChoice>(.default)
  private let unread = OSAllocatedUnfairLock(initialState: true)

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
    readStored()
  }

  /// The current choice.
  public var choice: DoubleTapChoice {
    readStored()
    return cell.value
  }

  /// Stores `choice` and applies it.
  ///
  /// - Throws: when the preferences refuse the write; the choice does not change then.
  public func set(_ choice: DoubleTapChoice) throws {
    try preferences.putString(Self.kindKey, choice.kind.rawValue)
    try preferences.putString(Self.emojiKey, choice.emoji)
    unread.withLock { $0 = false }
    cell.value = choice
  }

  /// The stored choice was removed (the preferences were erased).
  public func reset() {
    unread.withLock { $0 = false }
    cell.value = .default
  }

  private func readStored() {
    guard unread.withLock({ $0 }) else { return }
    let kind: String?
    let emoji: String?
    do {
      kind = try preferences.getString(Self.kindKey)
      emoji = try preferences.getString(Self.emojiKey)
    } catch { return }
    unread.withLock { $0 = false }
    cell.value = DoubleTapChoice(
      kind: kind.flatMap(DoubleTapKind.init(name:)) ?? DoubleTapChoice.default.kind,
      emoji: emoji.flatMap { stored in
        ReactionRules.quickEmoji.first { KotlinText.equals($0, stored) }
      } ?? DoubleTapChoice.default.emoji)
  }
}
