/// What the system lets the app show, as Settings needs it (`docs/protocols/push.md`,
/// "Registration").
public struct NotificationAccess: Sendable, Hashable {
  /// The user allows Nyx's notifications.
  public var notificationsEnabled: Bool
  /// The app asks for full-screen intents, for the call ring, and Android does not let it use them,
  /// so Settings offers the system screen that allows it. iOS has no such permission and reports
  /// false.
  public var fullScreenIntentBlocked: Bool

  public init(notificationsEnabled: Bool, fullScreenIntentBlocked: Bool) {
    self.notificationsEnabled = notificationsEnabled
    self.fullScreenIntentBlocked = fullScreenIntentBlocked
  }
}

/// What a notification says arrived, and all it says (`docs/protocols/push.md`, "What a woken app
/// does"). Each kind has one fixed text and one notification
/// of its own; no notification names a sender, a conversation, an organisation or a count. The raw
/// value is the Kotlin name.
///
/// `chat`, `whistle` and `connection` are what an open socket stores and what a push wake carries;
/// `message` comes only from a wake the app cannot read.
public enum NotificationKind: String, Sendable, Hashable, CaseIterable {
  /// A message from a contact or in a group: "New message".
  case chat = "CHAT"

  /// A message in a whistle thread, an organisation's accept or close included: "New message", the
  /// same text as a chat, so a whistle cannot be told from a chat on the lock screen.
  case whistle = "WHISTLE"

  /// Someone accepted an invite of ours, or a solicited invite arrived: "New connection".
  case connection = "CONNECTION"

  /// Something arrived whose kind the app cannot read: a wake that opens under no device push key,
  /// or whose format or kinds the app does not know: the neutral "New message". Its
  /// tap opens the chat list.
  case message = "MESSAGE"

  /// Someone reacted to a message of ours: "Someone reacted to your message". It names no emoji,
  /// no person and no message. Only a stored reaction posts it; no wake carries it.
  case reaction = "REACTION"

  /// A call rang this locked phone and was cancelled before anyone answered: "Missed call". Only
  /// a cancel wake carries it.
  case missedCall = "MISSED_CALL"

  /// A call this phone already ended, declined or answered, was cancelled afterwards: "Call
  /// ended", shown without a sound. Only a cancel wake carries it.
  case callEnded = "CALL_ENDED"

  /// A group call rang here and nobody answered: "Missed call" too, but its tap opens the chat list,
  /// as the Calls tab lists no group calls. No wake carries it.
  case missedGroupCall = "MISSED_GROUP_CALL"
}
