/// Where a delete of a conversation can also reach the other side: the answer behind the "also
/// delete for ..." choice of the delete dialogs.
public enum DeleteReach {
  /// Whether deleting `conversation` can ask the other side to delete too: an `active` direct chat
  /// (`chat-delete`), an `active` group (the leave carries `"erase": true`) and a `pending` or
  /// `active` whistle (`erase` to the organisation). A closed conversation has nobody left to ask,
  /// and a note to self has no other side.
  public static func isOffered(for conversation: Conversation) -> Bool {
    switch conversation.type {
    case .direct, .group: conversation.status == .active
    case .whistle: conversation.status == .pending || conversation.status == .active
    case .noteToSelf: false
    }
  }
}
