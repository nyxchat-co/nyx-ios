import NyxDomain
import NyxL10n
import SwiftUI

/// The people the search offers before a query is typed: the title
/// "Recent" (`search_recent`) in Inter Light at white 0.75, and under it a row of the people's
/// avatars that scrolls sideways, 52 points with 16 point corners and 20 points apart, each
/// labelled with the person's name. iOS also writes the name under the avatar, on one line cut at
/// the end of its `itemWidth`, where Android shows the avatar alone.
///
/// A tap on an avatar calls `onContactClick`, and a press held for 400 ms calls
/// `onContactLongClick`, with a haptic tap, as Compose's `combinedClickable` does; Android hands
/// it a long-click callback that does nothing when there is none, so the haptic tap comes either
/// way. VoiceOver reads each avatar as a button and offers the long press as the action "More
/// options" (`chat_more_options`), as on a chat row.
public struct RecentContactsSection: View {
  @Environment(\.nyxTheme) private var theme
  /// White at 0.75, the title.
  static let titleAlpha: Float = 0.75
  /// The avatar's side, 52 dp.
  static let avatarSize: CGFloat = .ui(52)
  /// The avatar's corners, 16 dp.
  static let avatarCornerRadius: CGFloat = .ui(16)
  /// The width of a person's item: the avatar and a margin of 8 either side for the name.
  static let itemWidth: CGFloat = avatarSize + 2 * NyxDimensions.spacingSmall

  let recentContacts: [RecentContact]
  let onContactClick: (RecentContact) -> Void
  let onContactLongClick: ((RecentContact) -> Void)?

  public init(
    recentContacts: [RecentContact],
    onContactClick: @escaping (RecentContact) -> Void,
    onContactLongClick: ((RecentContact) -> Void)? = nil
  ) {
    self.recentContacts = recentContacts
    self.onContactClick = onContactClick
    self.onContactLongClick = onContactLongClick
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: .ui(12)) {
      Text(L10n.string(.searchRecent))
        .nyxTextStyleInLineBox(ComponentTextStyles.recentContactsTitle)
        .foregroundStyle(theme.colors.content.copy(alpha: Self.titleAlpha))
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(spacing: .ui(20)) {
          ForEach(recentContacts, id: \.userId) { contact in
            RecentContactAvatar(
              contact: contact,
              onTap: { onContactClick(contact) },
              onLongPress: onContactLongClick.map { callback in { callback(contact) } }
            )
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// One avatar of `RecentContactsSection`, which takes a tap and a long press.
struct RecentContactAvatar: View {
  @Environment(\.nyxTheme) private var theme
  let contact: RecentContact
  let onTap: () -> Void
  let onLongPress: (() -> Void)?

  @State private var isPressed = false
  @State private var longPresses = 0
  @Environment(\.nyxContentColor) private var contentColor

  var body: some View {
    VStack(spacing: NyxDimensions.spacingXSmall) {
      AvatarImage(
        name: contact.displayName,
        seed: contact.conversationId,
        imageURL: contact.avatarUrl.flatMap(URL.init(string:)),
        picture: contact.picture,
        size: RecentContactsSection.avatarSize,
        cornerRadius: RecentContactsSection.avatarCornerRadius,
        contentDescription: contact.displayName
      )
      // The avatar's description names the person already
      Text(contact.displayName)
        .nyxTextStyleInLineBox(NyxTypography.bodySmall)
        .foregroundStyle(theme.colors.content.copy(alpha: RecentContactsSection.titleAlpha))
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(width: RecentContactsSection.itemWidth)
        .accessibilityHidden(true)
    }
    // The clickable Box does not clip, so the ripple is the item's rectangle.
    .overlay {
      PressLayer(isPressed: isPressed, color: contentColor, shape: AnyShape(Rectangle()))
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: onTap)
    .onLongPressGesture(minimumDuration: ComposeMotion.longPressDuration) {
      longPresses += 1
      onLongPress?()
    } onPressingChanged: { pressing in
      isPressed = pressing
    }
    .sensoryFeedback(.impact, trigger: longPresses)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(.default, onTap)
    .accessibilityActions {
      if let onLongPress {
        Button(L10n.string(.chatMoreOptions), action: onLongPress)
      }
    }
  }
}

#Preview("RecentContactsSection") {
  RecentContactsSection(
    recentContacts: [
      RecentContact(
        userId: "1", conversationId: "chat-1", displayName: "Ana Marić", avatarUrl: nil,
        lastContactedAt: 0),
      RecentContact(
        userId: "2", conversationId: "chat-2", displayName: "Marko", avatarUrl: nil,
        lastContactedAt: 0),
      RecentContact(
        userId: "3", conversationId: "chat-3", displayName: "Jelena", avatarUrl: nil,
        lastContactedAt: 0),
    ],
    onContactClick: { _ in },
    onContactLongClick: { _ in }
  )
  .padding(.horizontal, .ui(20))
  .padding(.vertical, .ui(30))
  .frame(maxHeight: .infinity, alignment: .top)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
