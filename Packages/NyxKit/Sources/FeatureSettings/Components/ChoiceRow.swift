import NyxDesignSystem
import SwiftUI

/// One choice of a group, announced as a radio button with its state spoken.
struct ChoiceRow: View {
  let label: String
  let description: String?
  let isSelected: Bool
  var isEnabled = true
  let onSelect: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: NyxDimensions.spacingMedium) {
        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          Text(label)
            .settingsTextStyle(NyxTypography.titleMedium)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(
                alpha: isSelected ? SettingsDefaults.labelAlpha : SettingsDefaults.secondaryAlpha))
          if let description {
            Text(description)
              .settingsTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(
                theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        SelectionMark(selected: isSelected)
      }
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.settingsRowMinHeight)
    }
    .buttonStyle(NyxPressStyle())
    .disabled(!isEnabled)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(LockTimeoutItem.accessibilityTraits(isSelected: isSelected))
    .accessibilityValue(LockTimeoutItem.accessibilityValue(isSelected: isSelected))
  }
}
