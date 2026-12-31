import NyxDomain
import NyxL10n
import SwiftUI

/// What a row of the Chats or Whistles tab shows of a conversation: the values `ChatItem.kt`
/// reads from a `Conversation`, resolved by the caller.
public struct ChatItemModel: Identifiable, Hashable, Sendable {
  /// The tile at the start of the row.
  public enum Avatar: Hashable, Sendable {
    /// The other person of a direct chat: their picture, or the initials of `name`.
    case person(name: String, imageURL: URL?, picture: AttachmentImageRef? = nil)
    /// A direct chat whose other person is not known: a person glyph on a grey tile.
    case unknownPerson
    /// A group: its picture, or the initials of the row's title.
    case group(imageURL: URL?, picture: AttachmentImageRef? = nil)
    /// A whistle: the organisation's logo, or its initials (`OrgLogo`).
    case organization(logoURL: URL?)
    /// The note to self: a bookmark on the gradient of the own seed (`NoteToSelfAvatar`).
    case noteToSelf
  }

  /// Who sent the last message of a group, which the preview names.
  public enum GroupSender: Hashable, Sendable {
    /// This device's user: "You" (`chat_message_sender_you`).
    case you
    /// A member, or a member who left, by the name the caller resolved (`groupPreviewSender`).
    case named(String)
    /// A sender with no name and no DID: "Unknown User" (`chat_unknown_user`).
    case unknown

    /// The name the preview credits the message to.
    public var displayName: String {
      switch self {
      case .you: return L10n.string(.chatMessageSenderYou)
      case .named(let name): return name
      case .unknown: return L10n.string(.chatUnknownUser)
      }
    }
  }

  /// The last message of the conversation.
  public struct LastMessage: Hashable, Sendable {
    /// The message's text, or, for an attachment without a caption, the name of its kind
    /// ("Photo", "Voice message"), as `attachmentPreviewRes` picks it.
    public var preview: String
    /// For a group, who sent it, and nil for every other conversation.
    public var groupSender: GroupSender?
    /// The glyph before the text: how the call a call row previews went.
    public var icon: NyxIcon?
    /// When it was sent.
    public var timestamp: Date

    public init(
      preview: String, groupSender: GroupSender? = nil, icon: NyxIcon? = nil, timestamp: Date
    ) {
      self.preview = preview
      self.groupSender = groupSender
      self.icon = icon
      self.timestamp = timestamp
    }

    /// The line under the name: the preview, after the sender's name for a group
    /// (`chat_item_group_preview`, "Ana: See you").
    public var text: String {
      guard let groupSender else {
        return preview
      }
      return L10n.string(.chatItemGroupPreview, groupSender.displayName, preview)
    }
  }

  /// The conversation's id, which the row hands back on a tap.
  public var id: String
  /// The conversation's name: the person, the group or the organisation.
  public var title: String
  public var avatar: Avatar
  public var lastMessage: LastMessage?
  public var unreadCount: Int
  public var isMuted: Bool
  /// The row is pinned to the top of the list: a pin glyph sits beside its time.
  public var isPinned: Bool
  /// The user marked the row unread by hand: with no unread message of its own it shows a dot where
  /// the count would be.
  public var markedUnread: Bool
  /// An unread message of the chat mentions us: an `@` stands beside the count.
  public var mentionsUs: Bool
  /// The row's status chip: a whistle that is pending or closed, a group we left or were removed
  /// from, or a connection the other person has not accepted. Nil for every other conversation.
  public var status: StatusChipKind?
  /// The chat's disappearing-messages lifetime in seconds, 0 when the timer is off.
  public var disappearSecs: Int
  /// The text left in the chat's composer, which the row previews in place of the last message.
  public var draft: String?
  /// The chat runs on its own mailbox: a mask sits beside its time.
  public var isPrivate: Bool

  public init(
    id: String,
    title: String,
    avatar: Avatar,
    lastMessage: LastMessage? = nil,
    unreadCount: Int = 0,
    isMuted: Bool = false,
    isPinned: Bool = false,
    markedUnread: Bool = false,
    mentionsUs: Bool = false,
    status: StatusChipKind? = nil,
    disappearSecs: Int = 0,
    draft: String? = nil,
    isPrivate: Bool = false
  ) {
    self.id = id
    self.title = title
    self.avatar = avatar
    self.lastMessage = lastMessage
    self.unreadCount = unreadCount
    self.isMuted = isMuted
    self.isPinned = isPinned
    self.markedUnread = markedUnread
    self.mentionsUs = mentionsUs
    self.status = status
    self.disappearSecs = disappearSecs
    self.draft = draft
    self.isPrivate = isPrivate
  }

  /// The timer's lifetime in the shortest words of `locale`, such as "1 min" or "1 wk" (or, at
  /// `.narrow`, "1m" or "1w"), and nil when the timer is off.
  public static func timerText(
    _ secs: Int, locale: Locale = L10n.locale,
    width: Duration.UnitsFormatStyle.UnitWidth = .abbreviated
  ) -> String? {
    guard secs > 0 else { return nil }
    let unit: Duration.UnitsFormatStyle.Unit =
      if secs % 604_800 == 0 {
        .weeks
      } else if secs % 86_400 == 0 {
        .days
      } else if secs % 3_600 == 0 {
        .hours
      } else if secs % 60 == 0 {
        .minutes
      } else {
        .seconds
      }
    return Duration.seconds(secs)
      .formatted(.units(allowed: [unit], width: width).locale(locale))
  }

  /// Whether the row reads as unread, its name and preview in white (`hasUnreadMessages`): an
  /// unread message, or the mark by hand.
  public var isUnread: Bool {
    unreadCount > 0 || markedUnread
  }

  /// The time of the last message as the row shows it: hours and minutes on a 24 hour clock,
  /// `SimpleDateFormat("HH:mm", Locale.getDefault())` in the device's time zone.
  public static func timeText(
    _ date: Date,
    locale: Locale = L10n.locale,
    timeZone: TimeZone = .current
  ) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
  }
}

/// A conversation's row on the Chats and Whistles tabs: its avatar, its name with
/// the matches of `searchQuery` highlighted, the last message, and on the trailing side the muted
/// mark, the time, the status chip and the unread count.
///
/// A tap calls `onTap`, and a press held for 400 ms calls `onLongPress`, when there is one, with a
/// haptic tap, as Compose's `combinedClickable` does. VoiceOver reads the row as one button, in the
/// order it is drawn, and offers the long press as the action "More options"
/// (`chat_more_options`), or as `longPressActionLabel`; with that nil it offers none.
public struct ChatItem: View {
  @Environment(\.nyxTheme) private var theme

  let chat: ChatItemModel
  let searchQuery: String
  let isSelected: Bool
  let onTap: () -> Void
  let onLongPress: (() -> Void)?
  let longPressActionLabel: L10nKey?

  @State private var isPressed = false
  @State private var longPresses = 0
  @Environment(\.nyxContentColor) private var contentColor

  public init(
    _ chat: ChatItemModel,
    searchQuery: String = "",
    isSelected: Bool = false,
    onTap: @escaping () -> Void,
    onLongPress: (() -> Void)? = nil,
    longPressActionLabel: L10nKey? = .chatMoreOptions
  ) {
    self.chat = chat
    self.searchQuery = searchQuery
    self.isSelected = isSelected
    self.onTap = onTap
    self.onLongPress = onLongPress
    self.longPressActionLabel = longPressActionLabel
  }

  public var body: some View {
    let textColor = chat.isUnread ? theme.colors.content : theme.colors.contentSecondary
    HStack(spacing: .ui(16)) {
      ChatItemAvatar(
        avatar: chat.avatar,
        title: chat.title,
        seed: chat.id,
        size: NyxDimensions.avatarSizeListItem,
        cornerRadius: NyxDimensions.avatarCornerRadiusListItem
      )
      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        HighlightedText(
          chat.title,
          searchQuery: searchQuery,
          style: ComponentTextStyles.rowName,
          color: textColor,
          lineLimit: 1
        )
        if chat.lastMessage != nil || chat.draft != nil {
          HStack(spacing: NyxDimensions.spacingXSmall) {
            if let timer = ChatItemModel.timerText(chat.disappearSecs) {
              NyxIconView(
                icon: .clock, size: NyxDimensions.statusIconSize,
                label: L10n.string(.chatItemDisappearingDesc, timer)
              )
              .foregroundStyle(textColor)
              Text(timer)
                .nyxTextStyle(ComponentTextStyles.chatItemPreview)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .fixedSize()
                .accessibilityHidden(true)
              Text("\u{00B7}")
                .nyxTextStyle(ComponentTextStyles.chatItemPreview)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, NyxDimensions.spacingXSmall)
                .accessibilityHidden(true)
            }
            if let draft = chat.draft {
              (Text(L10n.string(.chatItemDraftPrefix) + " ")
                .foregroundStyle(theme.colors.accent.color) + Text(draft))
                .nyxTextStyle(ComponentTextStyles.chatItemPreview)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .accessibilityLabel(L10n.string(.chatItemDraftA11y, draft))
            } else if let lastMessage = chat.lastMessage {
              if let icon = lastMessage.icon {
                NyxIconView(icon: icon, size: NyxDimensions.statusIconSize)
                  .foregroundStyle(textColor)
              }
              Text(lastMessage.text)
                .nyxTextStyle(ComponentTextStyles.chatItemPreview)
                .foregroundStyle(textColor)
                .lineLimit(1)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      trailing
    }
    .padding(.horizontal, .ui(20))
    .padding(.vertical, .ui(15))
    .frame(maxWidth: .infinity)
    .background {
      if isSelected {
        Rectangle().fill(theme.colors.content.copy(alpha: Self.selectedRowAlpha))
      }
    }
    .overlay {
      PressLayer(isPressed: isPressed, color: contentColor, shape: AnyShape(Rectangle()))
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: onTap)
    .onLongPressGesture(minimumDuration: ComposeMotion.longPressDuration) {
      guard let onLongPress else {
        return
      }
      longPresses += 1
      onLongPress()
    } onPressingChanged: { pressing in
      isPressed = pressing
    }
    .sensoryFeedback(.impact, trigger: longPresses)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, onTap)
    .accessibilityActions {
      if let onLongPress, let longPressActionLabel {
        Button(L10n.string(longPressActionLabel), action: onLongPress)
      }
    }
  }

  @ViewBuilder
  private var trailing: some View {
    // A selected row shows its checkmark alone, in place of the whole trailing side
    if Self.trailingShowsCheckmarkOnly(isSelected: isSelected) {
      GlowCheckmark()
    } else {
      VStack(alignment: .trailing, spacing: .ui(4)) {
        HStack(spacing: NyxDimensions.spacingXSmall) {
          if chat.isMuted {
            MutedMark()
          }
          if chat.isPrivate {
            NyxIconView(
              icon: .mask,
              size: NyxDimensions.statusIconSize,
              label: L10n.string(.maxAnonymityChatLabel)
            )
            .foregroundStyle(theme.colors.contentSecondary)
          }
          if chat.isPinned {
            NyxIconView(
              icon: .pin,
              size: NyxDimensions.statusIconSize,
              label: L10n.string(.chatItemPinned)
            )
            .foregroundStyle(theme.colors.contentSecondary)
          }
          if let lastMessage = chat.lastMessage {
            Text(ChatItemModel.timeText(lastMessage.timestamp))
              .nyxTextStyle(ComponentTextStyles.chatItemTime)
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
              .foregroundStyle(theme.colors.contentSecondary)
          }
        }
        // Where a whistle or a connection stands, under the time rather than the preview
        if let status = chat.status {
          WhistleStatusChip(status)
        }
        // A row marked unread by hand with no unread message of its own shows a dot instead
        if chat.unreadCount > 0 {
          HStack(spacing: 0) {
            if chat.mentionsUs { MentionMark() }
            BadgeCount(count: chat.unreadCount)
          }
        } else if chat.markedUnread {
          Circle()
            .fill(theme.colors.content.color)
            .frame(width: Self.unreadDotSize, height: Self.unreadDotSize)
            .accessibilityLabel(L10n.string(.chatItemMarkedUnread))
        }
      }
    }
  }

  /// Whether the trailing side is the checkmark and nothing else: the time, the pills, the unread
  /// count and the muted and pinned marks all give way to it on a selected row.
  static func trailingShowsCheckmarkOnly(isSelected: Bool) -> Bool {
    isSelected
  }

  /// The tint of a selected row, white at 0.08.
  static let selectedRowAlpha: Float = 0.08
  /// The dot of a row marked unread by hand, 10 dp.
  static let unreadDotSize: CGFloat = .ui(10)
}

/// The avatar tile of a conversation in `ChatItem` (`ChatAvatar`), `size` square.
struct ChatItemAvatar: View {
  @Environment(\.nyxTheme) private var theme

  let avatar: ChatItemModel.Avatar
  let title: String
  /// The id of the chat, which colours a generated avatar.
  let seed: String
  let size: CGFloat
  let cornerRadius: CGFloat

  var body: some View {
    switch avatar {
    case .person(let name, let imageURL, let picture):
      AvatarImage(
        name: name,
        seed: seed,
        imageURL: imageURL,
        picture: picture,
        size: size,
        cornerRadius: cornerRadius,
        contentDescription: L10n.string(.contentDescUserAvatar, name)
      )
    case .unknownPerson:
      // Icon(Modifier.size(24.dp), tint = Color.White.copy(alpha = 0.7f))
      AvatarTile(size: size, cornerRadius: cornerRadius) {
        NyxIconView(
          icon: .user,
          size: .ui(24),
          label: L10n.string(.contentDescUserAvatar, "")
        )
      }
    case .group(let imageURL, let picture):
      AvatarImage(
        name: title,
        seed: seed,
        imageURL: imageURL,
        picture: picture,
        size: size,
        cornerRadius: cornerRadius,
        contentDescription: L10n.string(.contentDescGroupAvatar)
      )
    case .organization(let logoURL):
      OrgLogo(name: title, logoURL: logoURL, size: size, cornerRadius: cornerRadius)
    case .noteToSelf:
      NoteToSelfAvatar(size: size, cornerRadius: cornerRadius)
    }
  }
}

#Preview("ChatItem") {
  let now = Date()
  VStack(spacing: 0) {
    ChatItem(
      ChatItemModel(
        id: "1",
        title: "Ana Marić",
        avatar: .person(name: "Ana Marić", imageURL: nil),
        lastMessage: .init(preview: L10n.string(.chatMenuActionChat), timestamp: now),
        unreadCount: 3
      ),
      searchQuery: "ana",
      onTap: {}
    )
    ChatItem(
      ChatItemModel(
        id: "2",
        title: "Nyx",
        avatar: .group(imageURL: nil),
        lastMessage: .init(
          preview: L10n.string(.chatMenuActionDelete),
          groupSender: .you,
          timestamp: now
        ),
        isMuted: true,
        status: .groupLeft
      ),
      onTap: {}
    )
    ChatItem(
      ChatItemModel(
        id: "3",
        title: "The Daily Desk",
        avatar: .organization(logoURL: nil),
        unreadCount: 142,
        status: .whistlePending
      ),
      onTap: {}
    )
    ChatItem(
      ChatItemModel(id: "4", title: "", avatar: .unknownPerson),
      onTap: {}
    )
  }
  .frame(maxHeight: .infinity, alignment: .top)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
