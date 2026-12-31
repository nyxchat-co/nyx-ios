/// The offer of the Standard level to a person whose chats have waited for Tor for too long:
/// nyx-android's `StandardOffer`. `level` is the one in force, Medium or Maximum; `linked` is a
/// device that is not the account's main one.
public struct StandardOffer: Sendable, Hashable {
  public let level: PrivacyLevel
  public let linked: Bool

  public init(level: PrivacyLevel, linked: Bool) {
    self.level = level
    self.linked = linked
  }

  /// Only the main device at Medium gets the one tap: a linked device cannot lower the level, and
  /// Maximum is left in Settings.
  public var canSwitch: Bool { level == .tor && !linked }
}
