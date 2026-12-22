import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Onboarding, right after the PIN: how Nyx looks. Dark is selected, so Continue alone keeps what
/// the app has always been; a tap on another card applies it on the spot, behind this screen too,
/// and Settings, Appearance offers the same choice later.
public struct AppearanceSetupScreen: View {
  @State private var viewModel: AppearanceViewModel
  private let onContinue: () -> Void

  @Environment(\.nyxTheme) private var theme

  /// The padding at the sides and the space between the sections, 40 points.
  static let padding: CGFloat = .ui(40)

  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(36), lineHeight: .ui(40),
    letterSpacing: .ui(-1.8))
  static let subtitleStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))

  public init(viewModel: AppearanceViewModel, onContinue: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onContinue = onContinue
  }

  public var body: some View {
    GeometryReader { geometry in
      ScrollView {
        VStack(alignment: .leading, spacing: Self.padding) {
          Spacer()
            .frame(height: .ui(20))

          VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
            Text(L10n.string(.appearanceSetupTitle))
              .nyxTextStyle(Self.titleStyle)
              .foregroundStyle(theme.colors.content)
              .frame(maxWidth: .infinity, alignment: .leading)
              .accessibilityAddTraits(.isHeader)
            Text(L10n.string(.appearanceSetupSubtitle))
              .nyxTextStyle(Self.subtitleStyle)
              .foregroundStyle(theme.colors.contentSecondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          ThemeChoiceCards(selected: viewModel.mode, onSelect: viewModel.select)

          Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.padding)
        .frame(minHeight: geometry.size.height, alignment: .top)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background(theme.colors.background.color.ignoresSafeArea())
    .floatingBottomAction {
      GlassButton(
        L10n.string(.appearanceSetupContinue),
        size: .large,
        fillsWidth: true,
        icon: nil,
        action: onContinue
      )
    }
    .onboardingStepChrome()
    .task { await viewModel.observe() }
  }
}
