import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The bottom sheet that picks how long Nyx may stay in the background before it locks again.
///
/// Shaped like `LanguageSelectionModal` on purpose, with the same `BottomSheetModal` chrome and the
/// same `SelectionMark` on every row, because both pick exactly one and the user should
/// not have to learn a second pattern; four fixed rows need no search field. The screen blurs
/// itself behind it, as Android blurs the screen behind it with Haze.
struct LockTimeoutModal: View {
  let selected: AppLockTimeout
  let onSelect: (AppLockTimeout) -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.settingsLockTimeoutTitle), onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.spacingXSmall) {
        ForEach(AppLockTimeout.allCases, id: \.self) { timeout in
          LockTimeoutItem(label: timeout.label, isSelected: timeout == selected) {
            onSelect(timeout)
          }
        }
      }
      .frame(maxWidth: .infinity)
      // Android's `selectableGroup()`: the rows are one group of choices, under the sheet's
      // title header.
      .accessibilityElement(children: .contain)
    }
  }
}

/// One rung of the lock timeout sheet: its label, and the mark that shows whether it is the current
/// one.
struct LockTimeoutItem: View {
  let label: String
  let isSelected: Bool
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    // The press layer covers the row, where Android's `selectable` sits, before the background.
    Button(action: onClick) {
      HStack(spacing: 0) {
        Text(label)
          .settingsTextStyle(NyxTypography.titleMedium)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(
              alpha: isSelected ? SettingsDefaults.labelAlpha : SettingsDefaults.secondaryAlpha))
        Spacer(minLength: 0)
        SelectionMark(selected: isSelected)
      }
      // A 48 point touch target, taller than the 40 point language rows, as the sheet has four
      // rows only and room to spare.
      .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
      .background(
        isSelected
          ? theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.surfaceAlpha)
          : ComposeColors.transparent,
        in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusLarge)
      )
    }
    .buttonStyle(NyxPressStyle())
    // Android's `selectable(role = Role.RadioButton)` with its "Selected" and "Not selected"
    // `stateDescription`: the selected row has the selected trait, which VoiceOver says, and the
    // other rows say "Not selected" as their value, as the language rows do.
    .accessibilityElement(children: .combine)
    .accessibilityLabel(label)
    .accessibilityAddTraits(Self.accessibilityTraits(isSelected: isSelected))
    .accessibilityValue(Self.accessibilityValue(isSelected: isSelected))
  }

  /// The traits a row adds: the selected trait while it is the current timeout.
  static func accessibilityTraits(isSelected: Bool) -> AccessibilityTraits {
    isSelected ? [.isButton, .isSelected] : [.isButton]
  }

  /// What a row says of its state beyond its traits: "Not selected" for a row that is not the
  /// current timeout, nothing for the selected one, whose trait says it.
  static func accessibilityValue(isSelected: Bool) -> String {
    isSelected ? "" : L10n.string(.settingsLockTimeoutNotSelected)
  }
}

extension AppLockTimeout {
  /// The key of the rung's label, kept beside the sheet rather than on the domain's enum, as
  /// Android keeps `labelRes()`.
  var labelKey: L10nKey {
    switch self {
    case .thirtySeconds: .settingsLockTimeout30Seconds
    case .oneMinute: .settingsLockTimeout1Minute
    case .fiveMinutes: .settingsLockTimeout5Minutes
    case .fifteenMinutes: .settingsLockTimeout15Minutes
    }
  }

  /// The rung's label in the app's language.
  var label: String { L10n.string(labelKey) }
}

#Preview("LockTimeoutModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    LockTimeoutModal(selected: .oneMinute, onSelect: { _ in }, onDismiss: {})
  }
  .nyxTheme()
}
