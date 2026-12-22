import NyxL10n
import SwiftUI

/// The chooser the "+" button of the Chats tab and of the Whistles tab opens
/// (`components/NewChatChooserSheet.kt`), the same four choices on both: start a one-to-one chat,
/// start a group, start a whistle, or open the note to self.
///
/// The button opens this sheet and the paths branch here. A tap on the dimmed screen, or
/// VoiceOver's escape gesture, calls `onDismiss`.
///
/// It lives in the design system so that the Chats and Whistles features, which see no sibling,
/// share one sheet.
public struct NewChatChooserSheet: View {
  let onDismiss: () -> Void
  let onNewChatClick: () -> Void
  let onNewGroupClick: () -> Void
  let onNewWhistleClick: () -> Void
  let onNoteToSelfClick: () -> Void

  public init(
    onDismiss: @escaping () -> Void,
    onNewChatClick: @escaping () -> Void,
    onNewGroupClick: @escaping () -> Void,
    onNewWhistleClick: @escaping () -> Void,
    onNoteToSelfClick: @escaping () -> Void
  ) {
    self.onDismiss = onDismiss
    self.onNewChatClick = onNewChatClick
    self.onNewGroupClick = onNewGroupClick
    self.onNewWhistleClick = onNewWhistleClick
    self.onNoteToSelfClick = onNoteToSelfClick
  }

  public var body: some View {
    BottomSheetModal(title: L10n.string(.newChatChooserTitle), onDismiss: onDismiss) {
      NewChatChooserContent(
        onNewChatClick: onNewChatClick, onNewGroupClick: onNewGroupClick,
        onNewWhistleClick: onNewWhistleClick, onNoteToSelfClick: onNoteToSelfClick)
    }
  }
}

/// The options, without the sheet: the half of `NewChatChooserSheet` a preview draws alone.
struct NewChatChooserContent: View {
  let onNewChatClick: () -> Void
  let onNewGroupClick: () -> Void
  let onNewWhistleClick: () -> Void
  let onNoteToSelfClick: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      ChooserRow(
        icon: .messageCircle,
        title: L10n.string(.newChatChooserDirectTitle),
        subtitle: L10n.string(.newChatChooserDirectSubtitle),
        onClick: onNewChatClick
      )

      ChooserRow(
        icon: .users,
        title: L10n.string(.groupNewGroup),
        subtitle: L10n.string(.newChatChooserGroupSubtitle),
        onClick: onNewGroupClick
      )

      ChooserRow(
        icon: .bellSchool,
        title: L10n.string(.newChatChooserWhistleTitle),
        subtitle: L10n.string(.newChatChooserWhistleSubtitle),
        onClick: onNewWhistleClick
      )

      ChooserRow(
        icon: .bookmark,
        title: L10n.string(.noteToSelfTitle),
        subtitle: L10n.string(.newChatChooserNoteSubtitle),
        onClick: onNoteToSelfClick
      )
    }
    .frame(maxWidth: .infinity)
  }
}

/// One option of the chooser: an icon, a title, and a line saying what it does.
///
/// VoiceOver reads the row as one button and says its title as the hint, Android's
/// `onClickLabel`. The icon is decorative: the title beside it names the action.
struct ChooserRow: View {
  /// The subtitle, `onSurface` at 0.6.
  static let subtitleAlpha: Float = 0.6

  let icon: NyxIcon
  let title: String
  let subtitle: String
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    // The press layer covers the whole padded row, where Android's `clickable` sits.
    Button(action: onClick) {
      HStack(spacing: NyxDimensions.spacingLarge) {
        NyxIconView(icon: icon, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(theme.colorScheme.onSurface)

        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          Text(title)
            .nyxTextStyleInLineBox(NyxTypography.titleMedium)
            .foregroundStyle(theme.colorScheme.onSurface)
          Text(subtitle)
            .nyxTextStyleInLineBox(NyxTypography.bodySmall)
            .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: Self.subtitleAlpha))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.listItemVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityHint(title)
  }
}

#Preview("NewChatChooserContent") {
  NewChatChooserContent(
    onNewChatClick: {}, onNewGroupClick: {}, onNewWhistleClick: {}, onNoteToSelfClick: {}
  )
  .frame(maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}

#Preview("NewChatChooserSheet") {
  NewChatChooserSheet(
    onDismiss: {}, onNewChatClick: {}, onNewGroupClick: {}, onNewWhistleClick: {},
    onNoteToSelfClick: {}
  )
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
