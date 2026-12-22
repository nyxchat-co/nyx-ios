import NyxL10n
import SwiftUI

/// A bottom modal for important information, warnings and confirmations: a red
/// warning icon (or `icon`, tinted with the content colour when `iconUsesContentColor`), `title`, `message`, a primary `FlatButton` when `primaryButtonText` is set and, when `secondaryButtonText` is
/// set, a text button under it, and a second one under that for `tertiaryButtonText`. Nothing is drawn while `isVisible` is false.
///
/// While `isDismissible`, a tap on the dimmed screen or VoiceOver's escape gesture (Android's back
/// press) calls `onDismiss`; otherwise only the buttons close it. The secondary button calls
/// `onSecondaryClick`, or `onDismiss` when that is nil.
///
/// It draws over the whole screen, so a screen places it above its content.
public struct InfoModal: View {
  @Environment(\.nyxTheme) private var theme
  /// The padding around the content, 40 dp on every side.
  static let padding: CGFloat = .ui(40)
  /// The space between the icon and the texts, 25 dp.
  static let spacing: CGFloat = .ui(25)
  /// The warning icon, 40 dp.
  static let iconSize: CGFloat = .ui(40)

  let isVisible: Bool
  let title: String
  let message: String
  let primaryButtonText: String?
  let secondaryButtonText: String?
  let tertiaryButtonText: String?
  let onTertiaryClick: (() -> Void)?
  let onPrimaryClick: () -> Void
  let onSecondaryClick: (() -> Void)?
  let onDismiss: () -> Void
  let isDismissible: Bool
  let icon: NyxIcon
  let iconUsesContentColor: Bool

  /// Android's `isError` changes nothing on screen and has no counterpart.
  public init(
    isVisible: Bool,
    title: String,
    message: String,
    primaryButtonText: String?,
    secondaryButtonText: String? = nil,
    tertiaryButtonText: String? = nil,
    onPrimaryClick: @escaping () -> Void,
    onSecondaryClick: (() -> Void)? = nil,
    onTertiaryClick: (() -> Void)? = nil,
    onDismiss: @escaping () -> Void,
    isDismissible: Bool = true,
    icon: NyxIcon = .alertTriangle,
    iconUsesContentColor: Bool = false
  ) {
    self.isVisible = isVisible
    self.title = title
    self.message = message
    self.primaryButtonText = primaryButtonText
    self.secondaryButtonText = secondaryButtonText
    self.tertiaryButtonText = tertiaryButtonText
    self.onTertiaryClick = onTertiaryClick
    self.onPrimaryClick = onPrimaryClick
    self.onSecondaryClick = onSecondaryClick
    self.onDismiss = onDismiss
    self.isDismissible = isDismissible
    self.icon = icon
    self.iconUsesContentColor = iconUsesContentColor
  }

  public var body: some View {
    if isVisible {
      BottomDialog(
        scrimColor: theme.colors.scrim,
        sheetColor: theme.colors.sheetGlass,
        onScrimTap: isDismissible ? onDismiss : nil,
        onEscape: isDismissible ? onDismiss : nil
      ) {
        VStack(spacing: NyxDimensions.sectionGap) {
          VStack(spacing: Self.spacing) {
            NyxIconView(
              icon: icon,
              size: Self.iconSize,
              label: L10n.string(.contentDescWarningModal)
            )
            .foregroundStyle(iconUsesContentColor ? theme.colors.content : theme.colors.errorText)
            VStack(spacing: NyxDimensions.textGap) {
              Text(title)
                .nyxTextStyle(ComponentTextStyles.modalTitle)
                .foregroundStyle(theme.colors.content)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
              Text(message)
                .nyxTextStyle(ComponentTextStyles.modalMessage)
                .foregroundStyle(theme.colors.content)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            }
          }
          if let primaryButtonText {
            buttons(primary: primaryButtonText)
          }
        }
        .frame(maxWidth: .infinity)
        .padding(Self.padding)
      }
    }
  }

  private func buttons(primary: String) -> some View {
    ModalButtons(
      primary: primary, icon: .arrowNarrowRight, onPrimary: onPrimaryClick,
      cancel: secondaryButtonText, onCancel: onSecondaryClick ?? onDismiss,
      tertiary: tertiaryButtonText, onTertiary: onTertiaryClick ?? onDismiss)
  }
}

#Preview("InfoModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    InfoModal(
      isVisible: true,
      title: L10n.string(.biometricsPromptTitle),
      message: L10n.string(.biometricsSubtitleMain),
      primaryButtonText: L10n.string(.biometricsButtonGoToSettings),
      secondaryButtonText: L10n.string(.biometricsMaybeLater),
      onPrimaryClick: {},
      onDismiss: {}
    )
  }
  .nyxTheme()
}
