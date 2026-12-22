import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The bottom sheet that picks how large message text is drawn, Small, Normal, Large or Extra
/// large: nyx-android's `MessageTextSizeModal`. A sample bubble at the chosen size stands above the
/// rows, which are those of `MediaQualityModal`. A tap stores the size and leaves the sheet open;
/// Done, a tap on the scrim and the escape gesture close it.
struct MessageTextSizeModal: View {
  let selected: MessageTextSize
  /// The sample bubble at a size, which the chat module draws.
  let sample: (MessageTextSize) -> AnyView
  let onSelect: (MessageTextSize) -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.settingsMessageTextSize), onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.spacingXSmall) {
        sample(selected)
          .padding(.bottom, NyxDimensions.spacingSmall)
        VStack(spacing: NyxDimensions.spacingXSmall) {
          ForEach(MessageTextSize.allCases, id: \.self) { size in
            LockTimeoutItem(label: size.label, isSelected: size == selected) {
              onSelect(size)
            }
          }
        }
        .accessibilityElement(children: .contain)
        GlassButton(
          L10n.string(.backupActionDone), size: .large, fillsWidth: true,
          action: onDismiss
        )
        .bottomAction()
      }
      .frame(maxWidth: .infinity)
    }
  }
}

extension MessageTextSize {
  /// The key of the size's label, kept beside the sheet rather than on the domain's enum, as
  /// Android keeps `labelRes()`.
  var labelKey: L10nKey {
    switch self {
    case .small: .settingsMessageTextSizeSmall
    case .normal: .settingsMessageTextSizeNormal
    case .large: .settingsMessageTextSizeLarge
    case .extraLarge: .settingsMessageTextSizeExtraLarge
    }
  }

  var label: String { L10n.string(labelKey) }
}

#Preview("MessageTextSizeModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    MessageTextSizeModal(
      selected: .default, sample: { _ in AnyView(EmptyView()) }, onSelect: { _ in }, onDismiss: {})
  }
  .nyxTheme()
}
