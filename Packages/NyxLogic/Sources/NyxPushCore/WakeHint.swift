import Foundation

/// One chat as the wake hints see it: its internal id, its mute and whether it is hidden.
public struct WakeChat: Sendable, Hashable {
  public var id: String
  /// When the mute ends, epoch milliseconds; nil when not muted.
  public var mutedUntilMs: Int64?
  public var isHidden: Bool
  /// A direct chat, whose id is local; a group's id is shared with its members.
  public var isDirect: Bool

  public init(id: String, mutedUntilMs: Int64?, isHidden: Bool, isDirect: Bool = true) {
    self.id = id
    self.mutedUntilMs = mutedUntilMs
    self.isHidden = isHidden
    self.isDirect = isDirect
  }
}

/// What a message wake may know about the chats (`docs/protocols/push.md`, "What a woken app
/// does"), kept in the push state because the extension opens no database. A wake names no chat, so
/// it is quiet only when every chat that can wake the phone is muted, and it opens a chat only
/// when there is one visible direct chat.
public struct WakeHint: Sendable, Hashable {
  public var quietUntilMs: Int64
  public var soleChat: String?

  /// The hint of `waking`, the live chats that are not blocked and not muted for good (those are
  /// advertised without a wake), at `nowMs`.
  public static func of(_ waking: [WakeChat], nowMs: Int64) -> WakeHint {
    let muted = waking.compactMap { $0.mutedUntilMs }.filter { $0 > nowMs }
    let quiet = !waking.isEmpty && muted.count == waking.count ? (muted.min() ?? 0) : 0
    // From the visible chats only, so a hidden chat leaves no trace, and only a direct chat's own id
    // may name a chat: a group's id is the same on every member's phone
    let visible = waking.filter { !$0.isHidden }
    let sole = visible.count == 1 && visible[0].isDirect ? visible[0].id : nil
    return WakeHint(quietUntilMs: quiet, soleChat: sole)
  }
}
