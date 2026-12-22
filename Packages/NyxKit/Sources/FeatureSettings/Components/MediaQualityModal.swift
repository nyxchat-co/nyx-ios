import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The bottom sheet that picks the quality of the photos and videos Nyx sends
/// (`docs/protocols/attachments.md`, "On the device"), Standard or HD.
///
/// Shaped like `LockTimeoutModal`, the other "pick exactly one of a few" sheet of Settings: its two
/// rows are `LockTimeoutItem`s under the same radio group and the same selection mark,
/// as Android's `MediaQualityItem` is a copy of its lock timeout row. The screen blurs itself
/// behind it.
struct MediaQualityModal: View {
  let selected: MediaQuality
  let onSelect: (MediaQuality) -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.settingsMediaQuality), onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.spacingXSmall) {
        ForEach(MediaQuality.allCases, id: \.self) { quality in
          LockTimeoutItem(label: quality.label, isSelected: quality == selected) {
            onSelect(quality)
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

extension MediaQuality {
  /// The key of the level's label, kept beside the sheet rather than on the domain's enum, as
  /// Android keeps `labelRes()`.
  var labelKey: L10nKey {
    switch self {
    case .standard: .settingsMediaQualityStandard
    case .hd: .settingsMediaQualityHd
    }
  }

  /// The level's label in the app's language.
  var label: String { L10n.string(labelKey) }
}

#Preview("MediaQualityModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    MediaQualityModal(selected: .standard, onSelect: { _ in }, onDismiss: {})
  }
  .nyxTheme()
}
