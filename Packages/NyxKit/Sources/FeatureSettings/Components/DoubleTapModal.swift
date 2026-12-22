import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The bottom sheet that picks what a double tap on a message does, React, Reply, Edit or Off:
/// nyx-android's `DoubleTapModal`. Choosing React shows the emoji of the quick reactions under it.
/// Its rows are the `LockTimeoutItem`s of the other choice sheets.
///
/// `onSelect` gets the choice and whether the sheet closes with it: it stays open on React, whose
/// emoji is still to pick.
struct DoubleTapModal: View {
  let selected: DoubleTapChoice
  let onSelect: (DoubleTapChoice, Bool) -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    BottomSheetModal(title: L10n.string(.settingsDoubleTap), onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.spacingXSmall) {
        ForEach(DoubleTapKind.allCases, id: \.self) { kind in
          LockTimeoutItem(label: kind.label, isSelected: kind == selected.kind) {
            var choice = selected
            choice.kind = kind
            onSelect(choice, kind != .react)
          }
        }
        if selected.kind == .react {
          Text(L10n.string(.settingsDoubleTapEmoji))
            .settingsTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha)
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
          ForEach(ReactionRules.quickEmoji, id: \.self) { emoji in
            LockTimeoutItem(label: emoji, isSelected: emoji == selected.emoji) {
              var choice = selected
              choice.emoji = emoji
              onSelect(choice, true)
            }
          }
        }
      }
      .frame(maxWidth: .infinity)
      .accessibilityElement(children: .contain)
    }
  }
}

extension DoubleTapKind {
  /// The key of the action's label, kept beside the sheet rather than on the domain's enum, as
  /// Android keeps `labelRes()`.
  var labelKey: L10nKey {
    switch self {
    case .react: .settingsDoubleTapReact
    case .reply: .settingsDoubleTapReply
    case .edit: .settingsDoubleTapEdit
    case .off: .settingsDoubleTapOff
    }
  }

  var label: String { L10n.string(labelKey) }
}

extension DoubleTapChoice {
  /// The row's value: "React ❤️" for a reaction, the action's name otherwise.
  var valueText: String {
    kind == .react ? L10n.string(.settingsDoubleTapReactValue, emoji) : kind.label
  }
}

#Preview("DoubleTapModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    DoubleTapModal(selected: .default, onSelect: { _, _ in }, onDismiss: {})
  }
  .nyxTheme()
}
