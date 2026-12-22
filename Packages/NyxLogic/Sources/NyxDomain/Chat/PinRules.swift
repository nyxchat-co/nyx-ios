/// What may be pinned, for how long, and how many at once. One definition for the message menu,
/// the sheet that asks how long, the repository and the receiver of a `pin` frame.
public enum PinRules {
  /// The most pins a chat holds: pinning one more drops the one with the smallest counter.
  public static let maxPins = 3

  /// How far ahead of the receiver's clock the counter of a pin may be: 24 h. A pin counter is the
  /// sender's clock, and a hostile one far ahead would win every later pin and unpin of the message.
  public static let maxFutureMs: Int64 = 24 * 60 * 60 * 1_000

  /// Whether a pin set to end at `until` still holds at `now`: 0 never ends.
  public static func isActive(until: Int64, now: Int64) -> Bool { until == 0 || until > now }

  /// Whether a pin in `conversation` can be taken off: only in an active direct chat or group, so
  /// not in a blocked chat or a group we have left.
  public static func canUnpin(in conversation: Conversation?) -> Bool {
    ReactionRules.takesControlFrames(conversation)
  }

  /// Whether `message` of `conversation` can be pinned: a stored message of a user that is not
  /// deleted, not view-once, not a line about the chat, and, when it is ours, already sent, in an
  /// active direct chat or group.
  public static func canPin(_ message: Message, in conversation: Conversation?) -> Bool {
    guard ReactionRules.takesControlFrames(conversation) else { return false }
    switch message.status {
    case .sending, .failed, .scheduled: return false
    case .sent, .delivered, .read: break
    }
    return !message.isDeleted && message.type != .system && !message.viewOnce
  }
}

/// How long a pin lasts, as the sheet offers it.
public enum PinDuration: CaseIterable, Sendable, Hashable {
  case day
  case week
  case month
  case forever

  /// The week is what the sheet has chosen when it opens.
  public static let preselected = PinDuration.week

  /// The `until` of a pin set at `now`, 0 for never.
  public func until(from now: Int64) -> Int64 {
    let day: Int64 = 24 * 60 * 60 * 1_000
    switch self {
    case .day: return now + day
    case .week: return now + 7 * day
    case .month: return now + 30 * day
    case .forever: return 0
    }
  }
}

/// What `ControlOutboxRepository.setPin(messageId:until:)` did.
public enum PinOutcome: Sendable, Hashable {
  /// The message is pinned here and every recipient is owed the pin.
  case pinned

  /// The pin is taken off and every recipient is owed the unpin.
  case unpinned

  /// Nothing was written: the message is gone, cannot be pinned, or the chat takes no pin.
  case refused
}
