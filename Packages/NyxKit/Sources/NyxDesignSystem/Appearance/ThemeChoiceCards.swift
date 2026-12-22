import NyxDomain
import NyxL10n
import SwiftUI

extension ThemeMode {
  var labelKey: L10nKey {
    switch self {
    case .dark: .appearanceThemeDark
    case .light: .appearanceThemeLight
    case .system: .appearanceThemeSystem
    }
  }
}

/// The three choices of palette as large preview cards: a small chat drawn in the palette each
/// stands for, with the phone's own setting shown as the two halves side by side. One card is
/// selected, with a check as well as a border so the choice does not rest on colour alone; a card
/// is a button that VoiceOver reads as selected or not. Nyx-android's `ThemeChoiceCards`.
public struct ThemeChoiceCards: View {
  let selected: ThemeMode
  let onSelect: (ThemeMode) -> Void

  public init(selected: ThemeMode, onSelect: @escaping (ThemeMode) -> Void) {
    self.selected = selected
    self.onSelect = onSelect
  }

  public var body: some View {
    HStack(alignment: .top, spacing: NyxDimensions.spacingSmall) {
      ForEach(ThemeMode.allCases, id: \.self) { mode in
        ThemeChoiceCard(mode: mode, isSelected: mode == selected) { onSelect(mode) }
      }
    }
    .frame(maxWidth: .infinity)
  }
}

private struct ThemeChoiceCard: View {
  let mode: ThemeMode
  let isSelected: Bool
  let onSelect: () -> Void

  @Environment(\.nyxTheme) private var theme

  private static let aspectRatio: CGFloat = 0.62
  private static let unselectedBorderAlpha: Float = 0.25
  private static let labelStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(14))
  private static let selectedLabelStyle = labelStyle.merging(fontWeight: .semiBold)

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
    Button(action: onSelect) {
      VStack(spacing: NyxDimensions.spacingSmall) {
        preview
          .aspectRatio(Self.aspectRatio, contentMode: .fit)
          .clipShape(shape)
          .overlay(alignment: .topTrailing) { check }
          .overlay(shape.strokeBorder(borderColor, lineWidth: borderWidth))
        Text(L10n.string(mode.labelKey))
          .nyxTextStyle(isSelected ? Self.selectedLabelStyle : Self.labelStyle)
          .foregroundStyle(theme.colors.content)
          .multilineTextAlignment(.center)
      }
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier(NyxTestTags.themeCard(mode))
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

  @ViewBuilder private var preview: some View {
    switch mode {
    case .dark: ThemePreview(palette: .dark)
    case .light: ThemePreview(palette: .light)
    case .system:
      // The light half over the dark one: a mask that draws only its trailing half
      ZStack {
        ThemePreview(palette: .dark)
        ThemePreview(palette: .light)
          .mask {
            HStack(spacing: 0) {
              Rectangle().hidden()
              Rectangle()
            }
          }
      }
    }
  }

  @ViewBuilder private var check: some View {
    if isSelected {
      // The mark every pick-one list shows.
      GlowCheckmark()
        .padding(NyxDimensions.spacingSmall)
    }
  }
}

/// A small chat in `palette`: a title, a received and a sent bubble, and the message field.
private struct ThemePreview: View {
  let palette: NyxPalette

  private static let titleWidth: CGFloat = 0.45
  private static let receivedWidth: CGFloat = 0.7
  private static let sentWidth: CGFloat = 0.6
  private static let receivedAlpha: Float = 0.14
  private static let fieldBorderAlpha: Float = 0.35
  private static let padding = NyxDimensions.spacingSmall
  private static let titleHeight = NyxDimensions.spacingSmall
  private static let bubbleHeight = NyxDimensions.spacingLarge
  private static let line = RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusMedium)

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width - 2 * Self.padding
      VStack(alignment: .leading, spacing: Self.padding) {
        Self.line.fill(palette.content.color)
          .frame(width: width * Self.titleWidth, height: Self.titleHeight)
        received(width: width)
        Self.line.fill(palette.accentBrush)
          .frame(width: width * Self.sentWidth, height: Self.bubbleHeight)
          .frame(maxWidth: .infinity, alignment: .trailing)
        received(width: width)
        Spacer(minLength: 0)
        Self.line
          .strokeBorder(
            palette.content.copy(alpha: Self.fieldBorderAlpha).color,
            lineWidth: NyxDimensions.borderWidthThin
          )
          .frame(height: Self.bubbleHeight)
      }
      .padding(Self.padding)
      .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
      .background(palette.background.color)
    }
    .accessibilityHidden(true)
  }

  private func received(width: CGFloat) -> some View {
    Self.line.fill(palette.content.copy(alpha: Self.receivedAlpha).color)
      .frame(width: width * Self.receivedWidth, height: Self.bubbleHeight)
  }
}

#Preview("ThemeChoiceCards") {
  ThemeChoiceCards(selected: .system, onSelect: { _ in })
    .padding()
    .background(NyxPalette.dark.background.color)
    .nyxTheme()
}
