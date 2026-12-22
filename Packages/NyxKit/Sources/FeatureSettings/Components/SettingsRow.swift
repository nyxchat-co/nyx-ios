import NyxDesignSystem
import SwiftUI

/// One tappable line in a `SettingsSection`: a label, optional supporting copy, and either a
/// current value or a trailing view of the caller's.
///
/// Accessibility:
/// - `onClickLabel` is what VoiceOver says the row does ("Change PIN"), as its hint, Android's
///   `onClickLabel`; it is required, as a row with no spoken action is one a VoiceOver user cannot
///   understand.
/// - The row is at least `NyxDimensions.settingsRowMinHeight` (56 points) tall, which clears the
///   48 point touch target.
/// - The chevron is decorative: the row's button trait already says it acts. `showChevron: false`
///   is for an informational row that goes nowhere.
struct SettingsRow<Trailing: View>: View {
  let label: String
  let onClick: () -> Void
  let onClickLabel: String
  var supportingText: String?
  var value: String?
  var enabled: Bool
  var showChevron: Bool
  /// The view in place of the chevron, or nil for none.
  let trailing: (() -> Trailing)?

  @Environment(\.nyxTheme) private var theme

  /// A row whose `trailing` view takes the place of the chevron, never of the value.
  init(
    label: String,
    onClick: @escaping () -> Void,
    onClickLabel: String,
    supportingText: String? = nil,
    value: String? = nil,
    enabled: Bool = true,
    showChevron: Bool = true,
    @ViewBuilder trailing: @escaping () -> Trailing
  ) {
    self.label = label
    self.onClick = onClick
    self.onClickLabel = onClickLabel
    self.supportingText = supportingText
    self.value = value
    self.enabled = enabled
    self.showChevron = showChevron
    self.trailing = trailing
  }

  var body: some View {
    // The press layer covers the whole padded row, where Android's `clickable` sits.
    Button(action: onClick) {
      HStack(spacing: NyxDimensions.spacingMedium) {
        // Not dimmed when disabled: the only disabled row is informational, not unavailable.
        SettingsRowText(label: label, supportingText: supportingText)
          .frame(maxWidth: .infinity, alignment: .leading)

        // Drawn whatever the trailing view: the trailing view takes the chevron's place, not the
        // value's.
        if let value {
          Text(value)
            .settingsTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha)
            )
            .lineLimit(1)
            .truncationMode(.tail)
            // Compose measures it before the weighted label column, so it keeps its width.
            .layoutPriority(1)
        }

        if let trailing {
          trailing()
        } else if showChevron {
          // Decorative: the row already says it acts. `chevron.forward` turns round in a
          // right-to-left language, as Android's auto-mirrored arrow does.
          NyxIconView(
            icon: .chevronRight, size: NyxDimensions.settingsRowTrailingIconSize
          )
          .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.chevronAlpha))
        }
      }
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.settingsRowMinHeight)
    }
    .buttonStyle(NyxPressStyle())
    .disabled(!enabled)
    .accessibilityHint(onClickLabel)
  }
}

extension SettingsRow where Trailing == EmptyView {
  /// A row with the chevron, or nothing, after its value.
  init(
    label: String,
    onClick: @escaping () -> Void,
    onClickLabel: String,
    supportingText: String? = nil,
    value: String? = nil,
    enabled: Bool = true,
    showChevron: Bool = true
  ) {
    self.label = label
    self.onClick = onClick
    self.onClickLabel = onClickLabel
    self.supportingText = supportingText
    self.value = value
    self.enabled = enabled
    self.showChevron = showChevron
    self.trailing = nil
  }
}
