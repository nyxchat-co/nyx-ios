import NyxDomain
import NyxL10n
import SwiftUI

/// What `ChatMenuModal` hands back when one of its actions is tapped. Closing a whistle, leaving a
/// group and searching have callbacks of their own.
public enum ChatMenuModalAction: CaseIterable, Hashable, Sendable {
  /// Open the conversation. The menu opens from the conversation or its row, where a tap already
  /// opens it, so the menu offers no entry for it; the case stays for the domain's sake, as
  /// Android's `ChatMenuAction.CHAT` does.
  case chat
  case mute
  case unmute
  case delete

  /// The key of the action's label.
  public var labelKey: L10nKey {
    switch self {
    case .chat: return .chatMenuActionChat
    case .mute: return .chatMenuActionMute
    case .unmute: return .chatMenuActionUnmute
    case .delete: return .chatMenuActionDelete
    }
  }

  /// The glyph of the action.
  public var icon: NyxIcon {
    switch self {
    case .chat: return .messageCircle
    case .mute: return .volumeOff
    case .unmute: return .volume2
    case .delete: return .trash
    }
  }
}

extension ChatMenuModalAction {
  /// The domain's action of the same name, which the view models take: Android's modal hands back
  /// a `ChatMenuAction` itself.
  public var chatMenuAction: ChatMenuAction {
    switch self {
    case .chat: return .chat
    case .mute: return .mute
    case .unmute: return .unmute
    case .delete: return .delete
    }
  }
}

/// The menu of a conversation: the conversation's avatar, name and muted line,
/// then Search, Media, links and files, Disappearing messages and Contact info when there is a callback for them,
/// Mute or Unmute, Close
/// whistle and Leave group when there is a callback for them, and Delete. It is the chat screen's own menu, and the sheet of a
/// single row on the lists: a list caller passes `actions`, the `ConversationAction`s the selection
/// bar offers for that row, and gets `onConversationAction`; the chat screen passes neither.
///
/// A tap on the dimmed screen, or VoiceOver's escape gesture, calls `onDismiss`. The menu does not
/// dismiss itself after an action; the caller decides, as on Android. It draws over the whole
/// screen, so a screen places it above its content. Android blurs the screen behind it when the
/// caller passes a `HazeState`; this view draws no blur.
public struct ChatMenuModal: View {
  @Environment(\.nyxTheme) private var theme

  let chat: ChatItemModel
  let onDismiss: () -> Void
  let onAction: (ChatMenuModalAction) -> Void
  let onVoiceCall: (() -> Void)?
  let onVideoCall: (() -> Void)?
  let callsDimmed: Bool
  let onCloseWhistle: (() -> Void)?
  let onLeaveGroup: (() -> Void)?
  let onSearch: (() -> Void)?
  let onMedia: (() -> Void)?
  let onTimer: (() -> Void)?
  let onContactInfo: (() -> Void)?
  let onBlock: (() -> Void)?
  let onUnblock: (() -> Void)?
  let onReport: (() -> Void)?
  let actions: [ConversationAction]?
  let onConversationAction: (ConversationAction) -> Void
  let onUseHere: (() -> Void)?

  /// `onUseHere` asks for a chat that does not work on this linked device yet, and heads the list.
  /// `onVoiceCall` and `onVideoCall` head the list when given; `callsDimmed` draws them dimmed for
  /// a call that cannot be placed right now, and their callbacks then say why.
  /// `onCloseWhistle` and `onLeaveGroup` nil leave their entries out: off the Chats tab, off
  /// direct chats, and off a whistle already closed or a group already left. `onSearch` is given
  /// by the conversation itself, so a nil one keeps the entry off the long-press menus of the list
  /// screens; so is `onMedia`, which opens the conversation's media screen. `onTimer` opens the
  /// choice of the disappearing-messages timer, and is nil where the chat cannot have one: on the
  /// list screens, in a whistle thread and in a chat that is closed. `onContactInfo` opens the
  /// contact sheet of a live one-to-one chat with a person, and is nil on the list screens, in a
  /// group, in a whistle and in the note to self. `onBlock` and `onUnblock` are given by a live
  /// one-to-one chat, whichever applies, and are nil everywhere else. `onReport` is given by a
  /// chat with a person and by a group, and is nil in a whistle thread, the note to self and the
  /// list screens.
  public init(
    chat: ChatItemModel,
    onDismiss: @escaping () -> Void,
    onAction: @escaping (ChatMenuModalAction) -> Void,
    onVoiceCall: (() -> Void)? = nil,
    onVideoCall: (() -> Void)? = nil,
    callsDimmed: Bool = false,
    onCloseWhistle: (() -> Void)? = nil,
    onLeaveGroup: (() -> Void)? = nil,
    onSearch: (() -> Void)? = nil,
    onMedia: (() -> Void)? = nil,
    onTimer: (() -> Void)? = nil,
    onContactInfo: (() -> Void)? = nil,
    onBlock: (() -> Void)? = nil,
    onUnblock: (() -> Void)? = nil,
    onReport: (() -> Void)? = nil,
    actions: [ConversationAction]? = nil,
    onConversationAction: @escaping (ConversationAction) -> Void = { _ in },
    onUseHere: (() -> Void)? = nil
  ) {
    self.onUseHere = onUseHere
    self.chat = chat
    self.onDismiss = onDismiss
    self.onAction = onAction
    self.onVoiceCall = onVoiceCall
    self.onVideoCall = onVideoCall
    self.callsDimmed = callsDimmed
    self.onCloseWhistle = onCloseWhistle
    self.onLeaveGroup = onLeaveGroup
    self.onSearch = onSearch
    self.onMedia = onMedia
    self.onTimer = onTimer
    self.onContactInfo = onContactInfo
    self.onBlock = onBlock
    self.onUnblock = onUnblock
    self.onReport = onReport
    self.actions = actions
    self.onConversationAction = onConversationAction
  }

  public var body: some View {
    BottomDialog(
      scrimColor: theme.colors.scrim.copy(alpha: 0.25),
      sheetColor: theme.colors.sheetGlass,
      onScrimTap: onDismiss,
      onEscape: onDismiss
    ) {
      VStack(spacing: 0) {
        header
          .padding(.ui(8))
        Spacer()
          .frame(height: .ui(12))
        menuItems
          .padding(.horizontal, .ui(8))
        Spacer()
          .frame(height: .ui(12))
      }
      .padding(.ui(12))
    }
  }

  private var header: some View {
    HStack(spacing: .ui(12)) {
      ChatMenuAvatar(avatar: chat.avatar, title: chat.title, seed: chat.id)
      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        Text(chat.title)
          .nyxTextStyle(ComponentTextStyles.rowName)
          .foregroundStyle(theme.colors.content)
        // Figma shows presence here. There is no presence signal, so the line says the one status
        // the row knows, whether the conversation is muted, and is left out when it is not.
        if chat.isMuted {
          Text(L10n.string(.chatMutedLabel))
            .nyxTextStyle(ComponentTextStyles.chatMenuStatus)
            .foregroundStyle(theme.colors.contentSecondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private var menuItems: some View {
    VStack(spacing: 0) {
      if let actions {
        ForEach(actions, id: \.self) { action in
          ChatMenuItem(label: L10n.string(action.labelKey), icon: action.icon) {
            onConversationAction(action)
          }
        }
      } else {
        ForEach(entries, id: \.self) { entry in
          ChatMenuItem(
            label: L10n.string(entry.labelKey), icon: entry.icon,
            dimmed: callsDimmed && (entry == .voiceCall || entry == .videoCall)
          ) {
            select(entry)
          }
        }
      }
    }
  }

  /// The entries under the header, top to bottom: Voice call and Video call when the caller gives
  /// them, Search, Media, links and files and Disappearing
  /// messages when the caller gives them, Mute or Unmute, Close whistle and Leave group when the caller gives them, then Delete. Search comes
  /// first: finding a message is the most common reason to open this menu from a chat. Close
  /// whistle and Leave group sit above Delete as the milder choice: closing ends the whistle and
  /// keeps the conversation readable, and leaving keeps the group's history on the device.
  var entries: [Entry] {
    var entries: [Entry] = []
    // What stands between the person and the rest of the chat
    if onUseHere != nil { entries.append(.useHere) }
    if onVoiceCall != nil { entries.append(.voiceCall) }
    if onVideoCall != nil { entries.append(.videoCall) }
    if onSearch != nil { entries.append(.search) }
    if onMedia != nil { entries.append(.media) }
    if onTimer != nil { entries.append(.timer) }
    if onContactInfo != nil { entries.append(.contactInfo) }
    // Nothing arrives in the note to self, so there is nothing to silence
    if chat.avatar != .noteToSelf { entries.append(chat.isMuted ? .unmute : .mute) }
    if onBlock != nil { entries.append(.block) }
    if onUnblock != nil { entries.append(.unblock) }
    if onReport != nil { entries.append(.report) }
    if onCloseWhistle != nil { entries.append(.closeWhistle) }
    if onLeaveGroup != nil { entries.append(.leaveGroup) }
    entries.append(.delete)
    return entries
  }

  /// A tap on `entry`: Search, Media, Close whistle and Leave group call their own callbacks, Mute,
  /// Unmute and Delete hand `onAction` their action.
  func select(_ entry: Entry) {
    switch entry {
    case .useHere: onUseHere?()
    case .voiceCall: onVoiceCall?()
    case .videoCall: onVideoCall?()
    case .search: onSearch?()
    case .media: onMedia?()
    case .timer: onTimer?()
    case .contactInfo: onContactInfo?()
    case .mute: onAction(.mute)
    case .unmute: onAction(.unmute)
    case .block: onBlock?()
    case .unblock: onUnblock?()
    case .report: onReport?()
    case .closeWhistle: onCloseWhistle?()
    case .leaveGroup: onLeaveGroup?()
    case .delete: onAction(.delete)
    }
  }

  /// One entry of the list under the header (`MenuItemsList`).
  enum Entry: Hashable {
    case useHere
    case voiceCall
    case videoCall
    case search
    case media
    case timer
    case contactInfo
    case mute
    case unmute
    case block
    case unblock
    case report
    case closeWhistle
    case leaveGroup
    case delete

    /// The key of the entry's label.
    var labelKey: L10nKey {
      switch self {
      case .useHere: return .linkedChatUseHere
      case .voiceCall: return .callVoiceCall
      case .videoCall: return .callVideoCall
      case .search: return .chatMenuActionSearch
      case .media: return .chatMenuActionMedia
      case .timer: return .chatMenuActionDisappearing
      case .contactInfo: return .chatMenuActionContactInfo
      case .mute: return ChatMenuModalAction.mute.labelKey
      case .unmute: return ChatMenuModalAction.unmute.labelKey
      case .block: return .chatMenuBlock
      case .unblock: return .chatMenuUnblock
      case .report: return .chatMenuReport
      case .closeWhistle: return .whistlesCloseAction
      case .leaveGroup: return .groupLeaveAction
      case .delete: return ChatMenuModalAction.delete.labelKey
      }
    }

    /// The glyph of the entry.
    var icon: NyxIcon {
      switch self {
      case .useHere: return .deviceLaptop
      case .voiceCall: return .phone
      case .videoCall: return .video
      case .search: return .search
      case .media: return .photo
      case .timer: return .clock
      case .contactInfo: return .infoCircle
      case .mute: return ChatMenuModalAction.mute.icon
      case .unmute: return ChatMenuModalAction.unmute.icon
      case .block: return .userMinus
      case .unblock: return .userCheck
      case .report: return .alertTriangle
      case .closeWhistle: return .circleMinus
      case .leaveGroup: return .logout
      case .delete: return ChatMenuModalAction.delete.icon
      }
    }
  }
}

/// The avatar of `ChatMenuModal`'s header (`UserInfoSection`): 36 points with 12 point corners.
/// Unlike `ChatItem`, a whistle shows a generated avatar of its name, labelled as a group's,
/// and a direct chat whose other person is not known shows none.
struct ChatMenuAvatar: View {
  /// 36 dp.
  static let size: CGFloat = .ui(36)
  /// 12 dp.
  static let cornerRadius: CGFloat = .ui(12)

  let avatar: ChatItemModel.Avatar
  let title: String
  /// The id of the chat, which colours a generated avatar.
  let seed: String

  var body: some View {
    switch avatar {
    case .person(let name, let imageURL, let picture):
      AvatarImage(
        name: name,
        seed: seed,
        imageURL: imageURL,
        picture: picture,
        size: Self.size,
        cornerRadius: Self.cornerRadius,
        contentDescription: L10n.string(.contentDescUserAvatar, name)
      )
    case .unknownPerson:
      EmptyView()
    case .group(let imageURL, let picture):
      AvatarImage(
        name: title,
        seed: seed,
        imageURL: imageURL,
        picture: picture,
        size: Self.size,
        cornerRadius: Self.cornerRadius,
        contentDescription: L10n.string(.contentDescGroupAvatar)
      )
    case .organization(let logoURL):
      OrgLogo(name: title, logoURL: logoURL, size: Self.size, cornerRadius: Self.cornerRadius)
    case .noteToSelf:
      NoteToSelfAvatar(size: Self.size, cornerRadius: Self.cornerRadius)
    }
  }
}

#Preview("ChatMenuModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    ChatMenuModal(
      chat: ChatItemModel(
        id: "1",
        title: "The Daily Desk",
        avatar: .organization(logoURL: nil),
        isMuted: true,
        status: .whistlePending
      ),
      onDismiss: {},
      onAction: { _ in },
      onCloseWhistle: {}
    )
  }
  .nyxTheme()
}
