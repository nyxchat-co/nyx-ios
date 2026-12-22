import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

extension PinDuration {
  fileprivate var labelKey: L10nKey {
    switch self {
    case .day: .pinDurationDay
    case .week: .pinDurationWeek
    case .month: .pinDurationMonth
    case .forever: .pinDurationForever
    }
  }
}

/// How long a message stays pinned: the four choices, a week chosen when the sheet opens, and the
/// button that pins it.
struct PinDurationSheet: View {
  @State private var choice = PinDuration.preselected

  let onPin: (PinDuration) -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.pinSheetTitle), onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.spacingMedium) {
        VStack(spacing: 0) {
          ForEach(PinDuration.allCases, id: \.self) { duration in
            ChatTimerOption(
              label: L10n.string(duration.labelKey), isSelected: duration == choice,
              onClick: { choice = duration })
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string(.pinSheetTitle))

        FlatButton(L10n.string(.pinActionPin), size: .large, fillsWidth: true) {
          onPin(choice)
        }
        .padding(.horizontal, NyxDimensions.paddingSmall)
      }
    }
  }
}

/// The one thing a pinned message's banner offers.
struct UnpinSheet: View {
  let onUnpin: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.pinBannerDescription), onDismiss: onDismiss) {
      VStack(spacing: 0) {
        ChatMenuItem(label: L10n.string(.pinActionUnpin), icon: .pinnedOff, action: onUnpin)
        ChatMenuItem(label: L10n.string(.buttonCancel), icon: .x, action: onDismiss)
      }
      .padding(.horizontal, NyxDimensions.paddingSmall)
    }
  }
}
