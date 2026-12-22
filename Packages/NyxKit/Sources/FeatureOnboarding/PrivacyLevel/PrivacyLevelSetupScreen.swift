import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Onboarding, right after the PIN: how far Nyx goes to hide the person. No level is selected
/// until one is tapped, and Continue stays off until then. Settings, Privacy level offers the same
/// choice later.
public struct PrivacyLevelSetupScreen: View {
  @State private var viewModel: PrivacyLevelSetupViewModel
  private let onContinue: (PostPrivacyLevelRoute) -> Void

  @Environment(\.nyxTheme) private var theme

  public init(
    viewModel: PrivacyLevelSetupViewModel, onContinue: @escaping (PostPrivacyLevelRoute) -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onContinue = onContinue
  }

  public var body: some View {
    GeometryReader { geometry in
      ScrollView {
        VStack(alignment: .leading, spacing: AppearanceSetupScreen.padding) {
          Spacer()
            .frame(height: .ui(20))

          VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
            Text(L10n.string(.privacySetupTitle))
              .nyxTextStyle(AppearanceSetupScreen.titleStyle)
              .foregroundStyle(theme.colors.content)
              .frame(maxWidth: .infinity, alignment: .leading)
              .accessibilityAddTraits(.isHeader)
            Text(L10n.string(.privacySetupSubtitle))
              .nyxTextStyle(AppearanceSetupScreen.subtitleStyle)
              .foregroundStyle(theme.colors.contentSecondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          VStack(spacing: NyxDimensions.spacingSmall) {
            ForEach(viewModel.levels, id: \.self) { level in
              LevelCard(level: level, isSelected: level == viewModel.selected) {
                viewModel.select(level)
              }
            }
          }
          .accessibilityElement(children: .contain)

          if viewModel.failed {
            Text(L10n.string(.onboardingCompleteFailed))
              .nyxTextStyle(AppearanceSetupScreen.subtitleStyle)
              .foregroundStyle(theme.colors.contentSecondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          Spacer(minLength: 0)
        }
        .padding(.horizontal, AppearanceSetupScreen.padding)
        .frame(minHeight: geometry.size.height, alignment: .top)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background(theme.colors.background.color.ignoresSafeArea())
    .floatingBottomAction {
      GlassButton(
        L10n.string(.privacySetupContinue),
        size: .large,
        fillsWidth: true,
        enabled: viewModel.canContinue,
        icon: nil,
        action: { Task { if await viewModel.confirm() { onContinue(viewModel.nextRoute) } } }
      )
    }
    .onboardingStepChrome()
  }
}

/// One level as a card, with the border of the appearance cards and the mark of every pick-one
/// list: a button that VoiceOver reads as selected or not.
private struct LevelCard: View {
  let level: PrivacyLevel
  let isSelected: Bool
  let onSelect: () -> Void

  @Environment(\.nyxTheme) private var theme

  private static let unselectedBorderAlpha: Float = 0.25
  private static let labelStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .semiBold, fontSize: .ui(16))
  private static let descriptionStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(14))

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
    Button(action: onSelect) {
      HStack(spacing: NyxDimensions.spacingMedium) {
        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          Text(L10n.string(level.nameKey))
            .nyxTextStyle(Self.labelStyle)
            .foregroundStyle(theme.colors.content)
          Text(L10n.string(level.descriptionKey))
            .nyxTextStyle(Self.descriptionStyle)
            .foregroundStyle(theme.colors.contentSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        SelectionMark(selected: isSelected)
      }
      .padding(NyxDimensions.spacingMedium)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(shape.strokeBorder(borderColor, lineWidth: borderWidth))
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private var borderColor: Color {
    isSelected
      ? theme.colors.content.color
      : theme.colors.content.copy(alpha: Self.unselectedBorderAlpha).color
  }

  private var borderWidth: CGFloat {
    isSelected ? NyxDimensions.borderWidthMedium : NyxDimensions.borderWidthThin
  }
}

extension PrivacyLevel {
  fileprivate var nameKey: L10nKey {
    switch self {
    case .standard: .privacyLevelStandard
    case .tor: .privacyLevelTor
    case .maximum: .privacyLevelMaximum
    }
  }

  fileprivate var descriptionKey: L10nKey {
    switch self {
    case .standard: .privacyLevelStandardDescription
    case .tor: .privacyLevelTorDescription
    case .maximum: .privacyLevelMaximumDescription
    }
  }
}
