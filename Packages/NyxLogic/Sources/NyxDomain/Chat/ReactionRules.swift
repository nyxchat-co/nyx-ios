/// What may be reacted to, with what, and what a tap does: nyx-android's `ReactionRules`. One
/// definition for the message menu, which offers the picker, the strip under a bubble, which
/// toggles, and the repository, which holds both to it.
///
/// A person has at most one reaction to a message. Tapping a different emoji replaces it, tapping
/// the one they have removes it.
public enum ReactionRules {
  /// The emoji the message menu offers, in order. A full picker needs no change on the wire: every
  /// emoji `EmojiRules` takes may be sent.
  public static let quickEmoji = ["👍", "❤️", "😂", "😮", "😢", "🙏"]

  /// What a double tap on a bubble sets: the heart, or takes it back when it is the one held (`after`).
  public static let quickReaction = quickEmoji[1]

  /// The reaction a person holds after tapping `tapped` while holding `current`: nil (none) when
  /// they are the same.
  public static func after(current: String?, tapped: String) -> String? {
    current.map { $0.isSameText(as: tapped) } == true ? nil : tapped
  }

  /// Whether `message` of `conversation` can be reacted to: a message that is not deleted and not a
  /// line about the chat and not one still scheduled, in an active direct chat or group. A whistle
  /// thread never takes a reaction: neither side may rewrite the other's record, and a source
  /// cannot learn that the newsroom ignores one. The note to self and a chat that is closed have
  /// nobody to tell.
  public static func canReact(_ message: Message, in conversation: Conversation?) -> Bool {
    guard takesControlFrames(conversation) else { return false }
    return !message.isDeleted && message.type != .system && message.status != .scheduled
  }

  /// Whether `conversation` is an active direct chat or group, not blocked, the only ones a reaction or an edit
  /// goes to.
  static func takesControlFrames(_ conversation: Conversation?) -> Bool {
    guard let conversation, conversation.status == .active, !conversation.blocked else {
      return false
    }
    return conversation.type == .direct || conversation.type == .group
  }
}
