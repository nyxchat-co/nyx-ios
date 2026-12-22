import NyxL10n
import SwiftUI

/// A thin full-width strip explaining the state of the screen or the conversation beneath it
/// (`WhistleBanner.kt`): `message` in `bodySmall` on a quiet wash of the content colour, and an optional trailing
/// `action`, typically a `WhistleBannerAction`.
///
/// It is at least `bannerMinHeight` tall, as `ErrorBanner` is, so the two
/// read as one family, and it grows past that when a long message wraps.
///
/// A banner appears without the user touching anything, so it speaks its message when it appears
/// and when the message changes, after what VoiceOver is saying, as Android's polite live region
/// does. VoiceOver reads the message as one element and the action, which carries its own button,
/// as another, as TalkBack keeps a clickable child out of the merged strip.
public struct WhistleBanner<Action: View>: View {
  let message: String
  let action: Action?

  @Environment(\.nyxTheme) private var theme

  /// A banner with a trailing `action`.
  public init(
    message: String,
    @ViewBuilder action: () -> Action
  ) {
    self.message = message
    self.action = action()
  }

  public var body: some View {
    HStack(spacing: NyxDimensions.spacingMedium) {
      Text(message)
        .nyxTextStyleInLineBox(NyxTypography.bodySmall)
        .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha))
        .frame(maxWidth: .infinity, alignment: .leading)
      if let action {
        action
      }
    }
    .padding(.horizontal, NyxDimensions.bannerHorizontalPadding)
    .padding(.vertical, NyxDimensions.spacingSmall)
    .frame(maxWidth: .infinity, minHeight: NyxDimensions.bannerMinHeight)
    .background(theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.neutralBannerAlpha))
    .accessibilityElement(children: .contain)
    .onAppear { PoliteAnnouncement.post(message) }
    .onChange(of: message) { PoliteAnnouncement.post(message) }
  }
}

extension WhistleBanner where Action == EmptyView {
  /// A banner with no action.
  public init(message: String) {
    self.message = message
    self.action = nil
  }
}

/// The trailing action inside a `WhistleBanner` (`WhistleBannerAction`): a bare label in
/// `bodySmall` and the brand accent, since the strip is only `bannerMinHeight` tall and a filled
/// button would double that.
///
/// The touch target is at least `minTouchTarget` tall and takes the press over the whole of it,
/// padding included. VoiceOver reads it as a button and says `label` as its hint, Android's
/// `onClickLabel`.
public struct WhistleBannerAction: View {
  let label: String
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(label: String, onClick: @escaping () -> Void) {
    self.label = label
    self.onClick = onClick
  }

  public var body: some View {
    Button(action: onClick) {
      Text(label)
        .nyxTextStyleInLineBox(NyxTypography.bodySmall)
        .foregroundStyle(theme.colorScheme.onBackground)
        .padding(.horizontal, NyxDimensions.spacingSmall)
        .frame(minHeight: NyxDimensions.minTouchTarget)
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityHint(label)
  }
}

#Preview("WhistleBanner") {
  VStack(spacing: NyxDimensions.spacingSmall) {
    WhistleBanner(message: L10n.string(.whistlesPendingBanner))
    WhistleBanner(message: L10n.string(.whistlesDirectoryOfflineHint)) {
      WhistleBannerAction(label: L10n.string(.errorActionRetry)) {}
    }
    WhistleBanner(message: L10n.string(.whistlesErrorSignatureInvalid))
  }
  .frame(maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
