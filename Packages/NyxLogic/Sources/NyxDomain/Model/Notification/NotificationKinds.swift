extension NotificationKind {
  /// The kind an arrival in a conversation of `type` posts: the whistle kind for a whistle thread,
  /// the chat kind for a contact or a group; both say "New message": nyx-android's
  /// `notificationKindOf`.
  ///
  /// A hidden conversation (`isHidden`) posts the chat kind whatever its type, so the shade, the
  /// notification text and the screen it opens say nothing of a hidden whistle.
  public static func of(type: ConversationType, isHidden: Bool) -> NotificationKind {
    if isHidden { return .chat }
    switch type {
    case .whistle: return .whistle
    // A frame never resolves to the note to self, which has no DID to address
    case .direct, .group, .noteToSelf: return .chat
    }
  }
}
