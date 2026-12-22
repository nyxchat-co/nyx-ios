import NyxDesignSystem
import NyxL10n
import SwiftUI

/// One kind filter, on or off.
///
/// Accessibility notes:
/// - VoiceOver reads it as a toggle with its state spoken as its value (Android's
///   `Role.Checkbox` plus an explicit `stateDescription`), because the only visual difference
///   between on and off is the fill, which a screen reader cannot see.
/// - The tappable box is at least `minTouchTarget` tall while the pill stays `chipHeight`, so the
///   48 point target is met without fattening the design.
///
/// A tap calls `onSelectedChange` with the opposite of `selected`, as `toggleable` does.
public struct WhistleFilterChip: View {
  let label: String
  let selected: Bool
  let onSelectedChange: (Bool) -> Void

  @Environment(\.nyxTheme) private var theme

  public init(label: String, selected: Bool, onSelectedChange: @escaping (Bool) -> Void) {
    self.label = label
    self.selected = selected
    self.onSelectedChange = onSelectedChange
  }

  public var body: some View {
    chip
      .frame(minHeight: NyxDimensions.minTouchTarget)
      .accessibilityRemoveTraits(.isButton)
      .accessibilityAddTraits(.isToggle)
      .accessibilityValue(Self.stateDescription(selected: selected))
  }

  @ViewBuilder private var chip: some View {
    if selected {
      GlassButton(
        label,
        size: .chip,
        icon: nil,
        fitsOneLine: true
      ) {
        onSelectedChange(false)
      }
    } else {
      Button {
        onSelectedChange(true)
      } label: {
        Text(label)
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(Self.unselectedContent(in: theme.colorScheme))
          .lineLimit(1)
          .truncationMode(.tail)
          .padding(.horizontal, NyxDimensions.chipHorizontalPadding)
          .padding(.vertical, NyxDimensions.chipVerticalPadding)
          .frame(minHeight: NyxDimensions.chipHeight)
          .grayFill(in: Capsule(), tone: .muted)
          .contentShape(Rectangle().inset(by: -ButtonSize.chip.hitSlop))
          .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
    }
  }

  /// The text of the unselected chip; its fill is the muted gray and the selected one is a
  /// `GlassButton`, as in `FilterButton`.
  static func unselectedContent(in scheme: NyxColorScheme) -> NyxColor {
    scheme.onSurface.copy(alpha: WhistleDefaults.secondaryAlpha)
  }

  /// The state VoiceOver speaks: "Selected" or "Not selected".
  static func stateDescription(selected: Bool) -> String {
    L10n.string(selected ? .whistlesFilterStateSelected : .whistlesFilterStateNotSelected)
  }
}

#Preview("WhistleFilterChip") {
  HStack(spacing: NyxDimensions.chipSpacing) {
    WhistleFilterChip(label: L10n.string(.whistlesFilterAllKinds), selected: true) { _ in }
    WhistleFilterChip(label: "Media", selected: false) { _ in }
  }
  .padding(NyxDimensions.contentPaddingHorizontal)
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
