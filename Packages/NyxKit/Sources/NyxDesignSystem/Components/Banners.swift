import NyxL10n
import SwiftUI

// The status strips of `ErrorBanner.kt`: an icon and a line of text, centred, on a tinted strip
// `bannerMinHeight` tall. An error stands on the settings card instead.

/// A temporary error, such as a code that could not be made: the warning triangle and the text on
/// a settings card (`SettingsCard`). A retry or another action follows the text as an underlined
/// button when `actionLabel` and `onAction` are given.
///
/// VoiceOver reads the icon's label and the message as one element, the action apart, and the
/// card speaks them when it appears and when its text changes, as the strips do.
public struct ErrorBanner: View {
  @Environment(\.nyxTheme) private var theme
  let message: String
  let actionLabel: String?
  let onAction: (() -> Void)?

  public init(message: String, actionLabel: String? = nil, onAction: (() -> Void)? = nil) {
    self.message = message
    self.actionLabel = actionLabel
    self.onAction = onAction
  }

  public var body: some View {
    let iconLabel = L10n.string(.contentDescError)
    SettingsCard {
      HStack(spacing: NyxDimensions.spacingMedium) {
        HStack(spacing: NyxDimensions.spacingMedium) {
          NyxIconView(icon: .alertTriangle, label: iconLabel)
            .foregroundStyle(theme.colors.content)
          Text(message)
            .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        if let actionLabel, let onAction {
          Button(action: onAction) {
            Text(actionLabel)
              .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
              .fontWeight(.semibold)
              .underline()
              .padding(.vertical, NyxDimensions.spacingSmall)
          }
          .buttonStyle(NyxPressStyle())
        }
      }
      .foregroundStyle(theme.colorScheme.onSurface)
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
    }
    .liveRegion(StatusBanner.announcement(iconLabel: iconLabel, message: message), .polite)
  }
}

/// This phone's clock is what stops messages from opening (an expired or not yet valid verdict),
/// on a quiet neutral strip: no alarm, since nothing is lost and the next frame that opens clears
/// it. Its clock icon is decoration, the line says it all.
public struct ClockFaultBanner: View {
  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    StatusBanner(
      background: theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.neutralBannerAlpha),
      icon: .refresh,
      iconLabel: "",
      message: L10n.string(.clockFaultBanner)
    )
  }
}

/// The strip every banner draws: `icon` 22 points and `message` 12 points apart, centred on
/// `background`, at least `bannerMinHeight` tall so the text can grow with Dynamic Type. An
/// action button follows the message, 12 points on, and VoiceOver reads it apart from the rest.
///
/// VoiceOver reads the icon's label and the message as one element, and the banner speaks them
/// when it appears and when its text changes, after what VoiceOver is saying, as Android's polite
/// live region does: a banner turns up without the user touching anything.
struct StatusBanner: View {
  @Environment(\.nyxTheme) private var theme
  /// The icon, 22 dp.
  static let iconSize: CGFloat = .ui(22)
  /// The space between the icon and the text, 12 dp.
  static let spacing: CGFloat = .ui(12)

  let background: NyxColor
  let icon: NyxIcon
  let iconLabel: String
  let message: String
  var actionLabel: String?
  var onAction: (() -> Void)?

  var body: some View {
    HStack(spacing: Self.spacing) {
      HStack(spacing: Self.spacing) {
        NyxIconView(
          icon: icon, size: Self.iconSize, label: iconLabel.isEmpty ? nil : iconLabel)
        Text(message)
          .nyxTextStyle(ComponentTextStyles.banner)
      }
      .accessibilityElement(children: .combine)
      if let actionLabel, let onAction {
        Button(action: onAction) {
          Text(actionLabel)
            .nyxTextStyle(ComponentTextStyles.banner)
            .fontWeight(.semibold)
            .underline()
            .padding(.vertical, NyxDimensions.spacingSmall)
        }
        .buttonStyle(NyxPressStyle())
      }
    }
    .foregroundStyle(theme.colors.content)
    .frame(maxWidth: .infinity, minHeight: NyxDimensions.bannerMinHeight)
    .background(background)
    .onAppear { announce() }
    .onChange(of: message) { announce() }
  }

  /// The announcement of the banner, its icon's label and its message as VoiceOver reads the
  /// combined element.
  nonisolated static func announcement(iconLabel: String, message: String) -> String {
    [iconLabel, message].filter { !$0.isEmpty }.joined(separator: ", ")
  }

  /// Speaks the banner at low priority, which VoiceOver queues until what it is saying is done.
  private func announce() {
    PoliteAnnouncement.post(Self.announcement(iconLabel: iconLabel, message: message))
  }
}

#Preview("Banners") {
  VStack(spacing: NyxDimensions.spacingSmall) {
    ClockFaultBanner()
    ErrorBanner(message: L10n.string(.qrGenerateErrorTitle))
  }
  .frame(maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
