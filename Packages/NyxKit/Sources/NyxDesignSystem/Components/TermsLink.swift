import NyxFoundation
import NyxL10n
import SwiftUI

/// The small "Terms & Privacy Policy" link that opens the terms page of the site in the browser.
/// The terms text lives on the site only, so it can change without an app release.
public struct TermsLink: View {
  /// The link's text: Inter 16 over a 20 point line, in Medium.
  static let linkStyle = NyxTextStyle.compose(
    fontFamily: .inter, fontWeight: .medium, fontSize: .ui(16), lineHeight: .ui(20))

  /// The address of the terms page in the language of the app's text.
  public static func url(localizer: Localizer = .shared) -> URL? {
    URL(string: "\(AppConstants.Site.baseURL)/\(localizer.string(.siteLanguage))/terms/")
  }

  /// The address of the privacy policy page, in the same language.
  public static func privacyURL(localizer: Localizer = .shared) -> URL? {
    URL(string: "\(AppConstants.Site.baseURL)/\(localizer.string(.siteLanguage))/privacy/")
  }

  private let localizer: Localizer

  @Environment(\.nyxTheme) private var theme
  @Environment(\.openURL) private var openURL
  @Environment(\.inAppNotifier) private var notifier

  public init(localizer: Localizer = .shared) {
    self.localizer = localizer
  }

  public var body: some View {
    Button(action: open) {
      Text(localizer.string(.welcomeTermsPrivacy))
        .underline()
        .nyxTextStyle(Self.linkStyle)
        .foregroundStyle(theme.colors.content)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func open() {
    guard let url = Self.url(localizer: localizer) else { return }
    openURL(url) { accepted in
      if !accepted { notifier?.show(.error, localizer.string(.chatLinkNoApp)) }
    }
  }
}

/// The two links a paywall must carry: "Terms of Use" and "Privacy Policy", each opening its page of
/// the site in the browser.
public struct PaywallLegalLinks: View {
  private let localizer: Localizer

  @Environment(\.nyxTheme) private var theme
  @Environment(\.openURL) private var openURL
  @Environment(\.inAppNotifier) private var notifier

  public init(localizer: Localizer = .shared) {
    self.localizer = localizer
  }

  public var body: some View {
    HStack(spacing: NyxDimensions.spacingMedium) {
      link(.paywallTermsLink, TermsLink.url(localizer: localizer))
      link(.paywallPrivacyLink, TermsLink.privacyURL(localizer: localizer))
    }
    .frame(maxWidth: .infinity)
  }

  private func link(_ key: L10nKey, _ url: URL?) -> some View {
    Button {
      guard let url else { return }
      openURL(url) { accepted in
        if !accepted { notifier?.show(.error, localizer.string(.chatLinkNoApp)) }
      }
    } label: {
      Text(localizer.string(key))
        .underline()
        .nyxTextStyle(TermsLink.linkStyle)
        .foregroundStyle(theme.colors.content)
        .frame(minHeight: NyxDimensions.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}
