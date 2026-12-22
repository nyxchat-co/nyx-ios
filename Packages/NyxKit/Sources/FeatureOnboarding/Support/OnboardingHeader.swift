import NyxDesignSystem
import SwiftUI

/// The title and subtitle at the top of the "About you" screen, the `topBar` of its `Scaffold` on
/// Android: 40 points in from the sides, 20 from the top and 40 above the content.
struct OnboardingHeader: View {
  @Environment(\.nyxTheme) private var theme
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(36), lineHeight: .ui(40),
    letterSpacing: .ui(-1.8))
  static let subtitleStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16), lineHeight: .ui(20),
    letterSpacing: 0)

  let title: String
  let subtitle: String

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title)
        .nyxTextStyle(Self.titleStyle)
        .foregroundStyle(theme.colors.content)
      Spacer()
        .frame(height: NyxDimensions.textGapTight)
      Text(subtitle)
        .nyxTextStyle(Self.subtitleStyle)
        .foregroundStyle(theme.colors.contentSecondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, .ui(40))
    .padding(.top, .ui(20))
    .padding(.bottom, .ui(40))
    .background(theme.colors.background)
  }
}
