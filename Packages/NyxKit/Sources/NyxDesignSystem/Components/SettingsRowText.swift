import SwiftUI

/// The text of a settings row: its label and, under it, the supporting paragraph.
///
/// The paragraph stands `SettingsDefaults.supportingTextSpacing` under the label, so a two-line
/// row reads as a title and its explanation and not as one block. `SettingsRow` and
/// `SettingsToggleRow` share it, so every settings row spaces its paragraph alike.
public struct SettingsRowText: View {
  let label: String
  let supportingText: String?
  let enabled: Bool

  @Environment(\.nyxTheme) private var theme

  public init(label: String, supportingText: String? = nil, enabled: Bool = true) {
    self.label = label
    self.supportingText = supportingText
    self.enabled = enabled
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: SettingsDefaults.supportingTextSpacing) {
      Text(label)
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(
          theme.colorScheme.onSurface.copy(
            alpha: enabled ? SettingsDefaults.labelAlpha : SettingsDefaults.disabledAlpha))
      if let supportingText {
        Text(supportingText)
          .nyxTextStyleInLineBox(NyxTypography.bodySmall)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))
      }
    }
  }
}
