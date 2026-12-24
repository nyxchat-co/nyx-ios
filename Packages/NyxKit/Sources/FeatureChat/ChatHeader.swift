import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Chat header with conversation info and actions.
///
/// In a group the title and subtitle block is tappable and opens the member list. A one-to-one
/// chat has no call buttons: its calls live in the More options menu.
struct ChatHeader: View {
  @Environment(\.nyxTheme) private var theme
  /// Bricolage Grotesque 16 with -0.8 letter spacing.
  static let titleStyle = NyxTextStyle.compose(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(16),
    letterSpacing: .ui(-0.8))
  /// Inter Regular 12.
  static let subtitleStyle = NyxTextStyle.compose(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(12))

  let title: String
  /// The id of the chat, which colours a generated avatar.
  let seed: String
  let subtitle: String?
  let isWhistle: Bool
  let isNoteToSelf: Bool
  let logoUrl: String?
  let picture: AttachmentImageRef?
  let isGroup: Bool
  let isMuted: Bool
  /// A chat on a mailbox of the maximum anonymity mode.
  var isPrivate = false
  let onBackClick: () -> Void
  let onHeaderClick: () -> Void
  let onMoreClick: () -> Void

  var body: some View {
    HStack(spacing: .ui(12)) {
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onBackClick) {
        NyxIconView(icon: .chevronLeft, label: L10n.string(.chatBack))
          .foregroundStyle(theme.colors.content)
      }

      if isGroup {
        Button(action: onHeaderClick) { identity }
          .buttonStyle(NyxPressStyle())
          .accessibilityHint(L10n.string(.contentDescGroupOpenMembers))
      } else {
        identity
      }

      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onMoreClick) {
        NyxIconView(icon: .dotsVertical, label: L10n.string(.chatMoreOptions))
          .foregroundStyle(theme.colors.content)
      }
    }
    .padding(.horizontal, .ui(20))
    .padding(.vertical, .ui(10))
  }

  /// The avatar, the title and the subtitle. The title next to the avatar names the conversation,
  /// so neither image carries a spoken label of its own.
  private var identity: some View {
    HStack(spacing: .ui(12)) {
      if isWhistle {
        // OrgLogo rather than AvatarImage: it keeps the organisation's logo out of the shared
        // image cache and refuses anything but https
        OrgLogo(
          name: title, logoURL: logoUrl.flatMap(URL.init(string:)),
          size: NyxDimensions.avatarSizeChatHeader,
          cornerRadius: NyxDimensions.avatarCornerRadiusChatHeader, contentDescription: nil)
      } else if isNoteToSelf {
        NoteToSelfAvatar(
          size: NyxDimensions.avatarSizeChatHeader,
          cornerRadius: NyxDimensions.avatarCornerRadiusChatHeader)
      } else {
        AvatarImage(
          name: title, seed: seed, picture: picture, size: NyxDimensions.avatarSizeChatHeader,
          cornerRadius: NyxDimensions.avatarCornerRadiusChatHeader, contentDescription: nil)
      }

      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        HStack(spacing: NyxDimensions.spacingXSmall) {
          Text(title)
            .nyxTextStyle(Self.titleStyle)
            .foregroundStyle(theme.colors.content)
            .lineLimit(1)
            .truncationMode(.tail)
          if isMuted {
            MutedMark()
              .layoutPriority(1)
          }
          if isPrivate {
            NyxIconView(
              icon: .mask, size: NyxDimensions.statusIconSize,
              label: L10n.string(.maxAnonymityChatLabel)
            )
            .foregroundStyle(theme.colors.contentSecondary)
            .layoutPriority(1)
          }
        }
        .accessibilityElement(children: .combine)

        // Deliberately not the online green: that token means "this person is online", and a
        // member count is not a presence signal
        if let subtitle {
          Text(subtitle)
            .nyxTextStyle(Self.subtitleStyle)
            .foregroundStyle(theme.colors.contentSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .contentShape(Rectangle())
  }
}
