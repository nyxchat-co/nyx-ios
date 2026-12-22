/// What may be forwarded, and where. One definition for the selection bar, which offers the
/// action, the picker, which lists the targets, and the use case, which holds both to it.
///
/// A forward is a new message of ours: no id, sender or chat of the source travels with it. So
/// nothing leaves a whistle thread (the organisation's words and a source's tips are the thread's
/// record) and nothing enters one, a view-once message never leaves its first look, and a deleted
/// message or a line about the chat has nothing to send.
public enum ForwardRules {
  /// The most messages one forward carries.
  public static let maxMessages = 30

  /// The most chats one forward goes to.
  public static let maxTargets = 10

  /// Whether `message` can be forwarded: a text, or an attachment message, that is not deleted, not
  /// view-once, not still scheduled and not a system line.
  public static func canForward(_ message: Message) -> Bool {
    if message.isDeleted || message.viewOnce || message.type == .system
      || message.status == .scheduled
    {
      return false
    }
    // A text with nothing in it has nothing to send
    return message.type != .text || !message.content.isBlank
  }

  /// Whether messages of `conversation` can be forwarded at all: not those of a whistle thread.
  public static func canForwardFrom(_ conversation: Conversation) -> Bool {
    conversation.type != .whistle
  }

  /// Whether `conversation` takes a forwarded message: an active direct chat with a contact who is
  /// not blocked, a group, or the note to self.
  public static func acceptsForward(_ conversation: Conversation) -> Bool {
    conversation.status == .active && !conversation.blocked
      && (conversation.type == .direct || conversation.type == .group
        || conversation.type == .noteToSelf)
  }
}
