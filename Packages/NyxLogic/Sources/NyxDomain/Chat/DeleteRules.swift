/// What a delete may ask of the other side of a chat.
public enum DeleteRules {
  /// Whether every message of `selected` can be deleted for everyone: a message of ours
  /// (`isOwn`), not deleted already and not still scheduled (which never left the device, so there
  /// is nothing to delete for anybody else), in an active direct chat or group. A whistle thread,
  /// the note to self and a chat that is closed never do. There is no time limit. The repository
  /// checks again against the DID each message was sent under, so this only decides whether the
  /// choice is offered.
  public static func canDeleteForEveryone(
    _ selected: [Message], in conversation: Conversation?, isOwn: (Message) -> Bool
  ) -> Bool {
    guard let conversation, !selected.isEmpty, conversation.status == .active,
      conversation.type == .direct || conversation.type == .group
    else { return false }
    return selected.allSatisfy {
      isOwn($0) && !$0.isDeleted && $0.type != .system && $0.status != .scheduled
    }
  }
}
