/// Which messages the author may edit: nyx-android's `EditRules`. One definition for the message
/// menu, which offers Edit, the composer, which leaves edit mode when its message stops
/// qualifying, and the repository, which holds both to it.
///
/// There is no time limit, as for a delete for everyone; the counterweight is the "edited" mark on
/// the bubble, and the earlier text is not kept.
public enum EditRules {
  /// Whether `message` of `conversation` can be edited: a text of ours (`isOwn`) that is not
  /// deleted, not view-once and not a line about the chat, in an active direct chat or group. A
  /// message still scheduled is edited by its own menu (`ScheduleRules`), which changes the row
  /// alone, with nobody to tell. An attachment message has no text to edit, a whistle thread keeps
  /// what was sent as the record both sides hold, and the note to self and a closed chat have
  /// nobody to tell. The repository checks again against the DID the message was sent under, so
  /// this only decides whether the choice is offered.
  public static func canEdit(_ message: Message, in conversation: Conversation?, isOwn: Bool)
    -> Bool
  {
    guard isOwn, ReactionRules.takesControlFrames(conversation) else { return false }
    return message.type == .text && message.status != .scheduled && !message.isDeleted
      && !message.viewOnce
  }
}
