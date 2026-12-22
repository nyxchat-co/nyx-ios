/// What a double tap on a message bubble does: nyx-android's `DoubleTapKind`. The raw value is the
/// Kotlin name, which is what the preferences store. The case order is the order shown.
public enum DoubleTapKind: String, Sendable, Hashable, CaseIterable {
  /// Sets, replaces or takes back our reaction with the chosen emoji.
  case react = "REACT"
  /// Starts a reply to the message.
  case reply = "REPLY"
  /// Edits the message, when it is ours and may be edited.
  case edit = "EDIT"
  /// Nothing: the tap is left to the bubble.
  case off = "OFF"

  /// The kind `name` is, or nil when it names none: a stored value is taken only when it is one of
  /// ours.
  public init?(name: String) {
    guard let kind = Self.allCases.first(where: { KotlinText.equals($0.rawValue, name) }) else {
      return nil
    }
    self = kind
  }
}

/// The double tap setting of this phone: what it does, and for `.react` with which emoji, one of
/// `ReactionRules.quickEmoji`.
public struct DoubleTapChoice: Sendable, Hashable {
  public var kind: DoubleTapKind
  public var emoji: String

  public init(kind: DoubleTapKind = .react, emoji: String = ReactionRules.quickReaction) {
    self.kind = kind
    self.emoji = emoji
  }

  public static let `default` = DoubleTapChoice()
}

/// What a double tap on one message ends up doing.
public enum DoubleTapOutcome: Sendable, Hashable {
  case react(String)
  case reply
  case edit
}

/// Turns the double tap setting into an action for one message, by the same checks the menu and the
/// swipe use: `ReactionRules` for a reaction, `EditRules` for an edit, and a message that is not
/// deleted, a line about the chat or still scheduled, in a chat that takes input, for a reply. Nil
/// when the chosen action does not apply to the message, or when the tap is turned off.
public enum DoubleTapRules {
  public static func resolve(
    _ choice: DoubleTapChoice, message: Message, in conversation: Conversation?, canReply: Bool,
    isOwn: Bool
  ) -> DoubleTapOutcome? {
    switch choice.kind {
    case .react:
      ReactionRules.canReact(message, in: conversation) ? .react(choice.emoji) : nil
    case .reply:
      canReply && !message.isDeleted && message.type != .system && message.status != .scheduled
        ? .reply : nil
    case .edit:
      canReply && EditRules.canEdit(message, in: conversation, isOwn: isOwn) ? .edit : nil
    case .off:
      nil
    }
  }
}
