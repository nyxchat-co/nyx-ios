import SwiftUI

/// The trailing mark of a row in a pick-one list: the `GlowCheckmark` for the chosen row, an empty
/// ring of the same disc size for the others, so every row shows that it can be chosen and none
/// changes size when the choice moves.
///
/// It is silent for VoiceOver. The row is the radio button and speaks its own state, and a label
/// here would make it say "selected" twice.
public struct SelectionMark: View {
  @Environment(\.nyxTheme) private var theme

  let selected: Bool

  public init(selected: Bool) {
    self.selected = selected
  }

  public var body: some View {
    ZStack {
      if selected {
        GlowCheckmark()
      } else {
        Circle()
          .strokeBorder(theme.colors.contentHint.color, lineWidth: NyxDimensions.borderWidthThin)
          .frame(width: GlowCheckmark.discSize, height: GlowCheckmark.discSize)
      }
    }
    .frame(
      width: GlowCheckmark.discSize + GlowCheckmark.frameSize,
      height: GlowCheckmark.discSize + GlowCheckmark.frameSize
    )
    .accessibilityHidden(true)
  }
}

#Preview("SelectionMark") {
  HStack(spacing: NyxDimensions.spacingLarge) {
    SelectionMark(selected: true)
    SelectionMark(selected: false)
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
