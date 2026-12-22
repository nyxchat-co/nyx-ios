import NyxDesignSystem
import SwiftUI

/// A titled group of settings rows on one glass card.
///
/// Slot-based rather than variant-based: a section is only ever "a heading plus some rows", and
/// what those rows are differs completely between Profile and Security.
struct SettingsSection<Content: View>: View {
  let title: String
  @ViewBuilder let content: () -> Content

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title)
        .settingsTextStyle(NyxTypography.titleLarge)
        .foregroundStyle(theme.colorScheme.onBackground)
        // A heading, so a VoiceOver user can move between sections instead of walking every row.
        .accessibilityAddTraits(.isHeader)

      Spacer()
        .frame(height: NyxDimensions.settingsSectionHeaderSpacing)

      SettingsCard(content: content)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The hairline between two rows of the same `SettingsSection`: nyx-android's
/// `SettingsSectionDivider`, inset to the rows' text so it reads as a separator rather than a card
/// edge.
struct SettingsSectionDivider: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Rectangle()
      .fill(theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.dividerAlpha))
      .frame(height: NyxDimensions.borderWidthThin)
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .accessibilityHidden(true)
  }
}
