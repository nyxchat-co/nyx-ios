import NyxDomain
import NyxL10n

extension ConversationAction {
  /// The label of the action in the selection bar and in the sheet of a single row.
  public var labelKey: L10nKey {
    switch self {
    case .pin: .conversationActionPin
    case .unpin: .conversationActionUnpin
    case .mute: .chatMenuActionMute
    case .unmute: .chatMenuActionUnmute
    case .archive: .conversationActionArchive
    case .unarchive: .conversationActionUnarchive
    case .markRead: .conversationActionMarkRead
    case .markUnread: .conversationActionMarkUnread
    case .hide: .chatMenuActionHide
    case .unhide: .conversationActionUnhide
    case .closeWhistle: .whistlesCloseAction
    case .delete: .chatMenuActionDelete
    }
  }

  /// The glyph of the action.
  public var icon: NyxIcon {
    switch self {
    case .pin: .pin
    case .unpin: .pinnedOff
    case .mute: .volumeOff
    case .unmute: .volume2
    case .archive, .unarchive: .archive
    case .markRead: .messageCircleCheck
    case .markUnread: .messageCircleUnread
    case .hide: .eyeOff
    case .unhide: .eye
    case .closeWhistle: .circleMinus
    case .delete: .trash
    }
  }
}
