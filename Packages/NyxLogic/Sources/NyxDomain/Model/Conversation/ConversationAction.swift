/// What the Chats list and the Whistles list can do to the conversations a long press selects: the
/// port of nyx-android's `ConversationAction`. The same list serves the selection bar and the
/// sheet of a single row, so one set of rules says what each offers (`ConversationActions`).
public enum ConversationAction: Sendable, Hashable, CaseIterable {
  case pin
  case unpin
  case mute
  case unmute
  case archive
  case unarchive
  case markRead
  case markUnread
  case hide
  case unhide
  /// Ends a whistle from the source's side; the thread stays readable.
  case closeWhistle
  case delete

  /// Asks one confirmation before it runs, for the whole selection.
  public var isDestructive: Bool {
    switch self {
    case .closeWhistle, .delete: true
    case .pin, .unpin, .mute, .unmute, .archive, .unarchive, .markRead, .markUnread, .hide, .unhide:
      false
    }
  }
}

/// The rules for which `ConversationAction`s a selection offers: nyx-android's
/// `ConversationActions`.
public enum ConversationActions {
  /// The actions offered for `selection`, in the order they are shown. An action is offered only
  /// when every selected row supports it:
  /// - the note to self takes only hide (reveal, in the hidden list) and delete: nothing arrives
  ///   in it, it is local, and it is always pinned first;
  /// - a chat or group takes pin (unpin when all are pinned), mute (unmute when all are muted, so
  ///   a mixed selection mutes), archive (unarchive when all are archived; the hidden list has
  ///   none, as a hidden chat lives only there), mark read (when any has unread messages, else mark unread), hide
  ///   and delete;
  /// - a whistle takes close (when any is still open), mute, archive, mark read (only while some
  ///   row is unread), hide and delete, and no pin and no mark unread;
  /// - `inHiddenList` swaps hide for reveal.
  public static func available(selection: [Conversation], inHiddenList: Bool = false)
    -> [ConversationAction]
  {
    if selection.isEmpty { return [] }
    let hide: ConversationAction = inHiddenList ? .unhide : .hide
    if selection.contains(where: \.isNoteToSelf) { return [hide, .delete] }
    let noWhistle = selection.allSatisfy { $0.type != .whistle }
    let allWhistles = selection.allSatisfy { $0.type == .whistle }
    var actions: [ConversationAction] = []
    if noWhistle { actions.append(selection.allSatisfy(\.isPinned) ? .unpin : .pin) }
    actions.append(selection.allSatisfy(\.isMuted) ? .unmute : .mute)
    if !inHiddenList { actions.append(selection.allSatisfy(\.isArchived) ? .unarchive : .archive) }
    if selection.contains(where: \.hasUnreadMessages) {
      actions.append(.markRead)
    } else if noWhistle {
      actions.append(.markUnread)
    }
    if allWhistles && selection.contains(where: { $0.status != .closed }) {
      actions.append(.closeWhistle)
    }
    actions.append(hide)
    actions.append(.delete)
    return actions
  }
}
