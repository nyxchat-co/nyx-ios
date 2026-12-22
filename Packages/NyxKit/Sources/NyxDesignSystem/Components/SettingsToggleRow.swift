import SwiftUI

/// A settings line whose whole row turns a switch on and off.
///
/// The row owns the interaction, not the switch, which takes no touches (`MaterialSwitch`), so
/// VoiceOver finds one control instead of two and the whole width takes the tap. VoiceOver reads
/// it as a toggle (Android's `Role.Switch`), says `toggleStateDescription` as its value (Android's
/// `stateDescription`) and `onToggleLabel` as its hint (Android's spoken action label).
///
/// Public, as the Whistles form builds its language row on it, as Android's `StartWhistleScreen`
/// does, rather than on a copy.
public struct SettingsToggleRow: View {
  let label: String
  let checked: Bool
  let onCheckedChange: (Bool) -> Void
  let onToggleLabel: String
  let toggleStateDescription: String
  let supportingText: String?
  let enabled: Bool

  @Environment(\.nyxTheme) private var theme

  public init(
    label: String,
    checked: Bool,
    onCheckedChange: @escaping (Bool) -> Void,
    onToggleLabel: String,
    toggleStateDescription: String,
    supportingText: String? = nil,
    enabled: Bool = true
  ) {
    self.label = label
    self.checked = checked
    self.onCheckedChange = onCheckedChange
    self.onToggleLabel = onToggleLabel
    self.toggleStateDescription = toggleStateDescription
    self.supportingText = supportingText
    self.enabled = enabled
  }

  public var body: some View {
    // The press layer covers the whole padded row, where Android's `toggleable` sits.
    Button {
      onCheckedChange(!checked)
    } label: {
      HStack(spacing: NyxDimensions.spacingMedium) {
        SettingsRowText(label: label, supportingText: supportingText, enabled: enabled)
          .frame(maxWidth: .infinity, alignment: .leading)

        MaterialSwitch(
          checked: checked,
          enabled: enabled,
          colors: Self.switchColors(theme.colorScheme)
        )
      }
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.settingsRowMinHeight)
    }
    .buttonStyle(NyxPressStyle())
    .disabled(!enabled)
    .accessibilityAddTraits(.isToggle)
    .accessibilityValue(toggleStateDescription)
    .accessibilityHint(onToggleLabel)
  }

  /// The switch's colours: `SwitchDefaults.colors` with the row's thumb, track and border.
  public static func switchColors(_ scheme: NyxColorScheme) -> MaterialSwitchColors {
    MaterialSwitchColors(
      scheme: scheme,
      // On is white with a dark thumb, not the brand colour: it reads as a plain on/off and
      // keeps the accent for actions
      checkedThumb: scheme.background,
      checkedTrack: scheme.onBackground,
      checkedBorder: scheme.onBackground,
      uncheckedThumb: scheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha),
      uncheckedTrack: scheme.onSurface.copy(alpha: SettingsDefaults.surfaceAlpha),
      uncheckedBorder: scheme.onSurface.copy(alpha: SettingsDefaults.borderAlpha)
    )
  }
}
