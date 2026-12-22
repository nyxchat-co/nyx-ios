/// What `ControlOutboxRepository.react(messageId:emoji:)` did.
public enum ReactionOutcome: Sendable, Hashable {
  /// The reaction is ours now, an emoji set or replaced, and every recipient is owed it.
  case set

  /// The tap was on the emoji we held: the reaction is removed and every recipient is owed the
  /// removal.
  case removed

  /// Nothing was written: the message is gone, deleted or a line about the chat, the chat takes no
  /// reaction, or the emoji is not one.
  case refused
}

/// What `ControlOutboxRepository.editMessage(messageId:text:linkPreview:)` did: nyx-android's
/// `EditOutcome`.
public enum EditOutcome: Sendable, Hashable {
  /// The text is replaced here and every recipient is owed the edit.
  case edited

  /// The text is what the message holds; nothing was written.
  case unchanged

  /// The new text has nothing to read in it or is over the chat budget; nothing was written.
  case invalid

  /// Nothing was written: the message is not ours to edit now (see `EditRules`), or the chat takes
  /// no edit.
  case refused
}
