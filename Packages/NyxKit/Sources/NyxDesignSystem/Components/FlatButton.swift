import NyxL10n
import SwiftUI

/// A pill button with a solid gray fill.
///
/// `enabled` false draws the button greyed out (`GrayTone.muted`, text at 0.25) and, as on
/// Android, leaves it tappable: `FlatButton.kt` never passes `enabled` to the Material `Button`, so
/// the tap still reaches `action` and VoiceOver does not call the button dimmed.
public struct FlatButton: View {
  @Environment(\.nyxTheme) private var theme
  let text: String
  let fillsWidth: Bool
  let enabled: Bool
  let size: ButtonSize
  let fitsOneLine: Bool
  let action: () -> Void

  /// The button pads by the glass ring it does not draw, so it is as tall as a `GlassButton` of
  /// the same `size`.
  public init(
    _ text: String,
    size: ButtonSize,
    fillsWidth: Bool = false,
    enabled: Bool = true,
    fitsOneLine: Bool = false,
    action: @escaping () -> Void
  ) {
    self.text = text
    self.size = size
    self.fillsWidth = fillsWidth
    self.enabled = enabled
    self.fitsOneLine = fitsOneLine
    self.action = action
  }

  public var body: some View {
    MaterialButton(
      containerColor: (enabled ? GrayTone.button : GrayTone.muted).color(in: theme.colors),
      contentColor: theme.colors.content,
      shape: AnyShape(RoundedRectangle(cornerRadius: .ui(50), style: .circular)),
      contentPadding: EdgeInsets(
        top: size.fillVerticalInset,
        leading: size.horizontalPadding,
        bottom: size.fillVerticalInset,
        trailing: size.horizontalPadding),
      fillsWidth: fillsWidth,
      action: action
    ) {
      Text(text)
        .nyxTextStyle(fitsOneLine ? size.textStyle.autoSized(size.fitAutoSize) : size.textStyle)
        .textAutoSize(fitsOneLine ? size.fitAutoSize : nil)
        .foregroundStyle(
          enabled ? theme.colors.content : theme.colors.content.copy(alpha: 0.25)
        )
        .contentShape(Rectangle().inset(by: -size.hitSlop))
    }
    // The room the white pill's glass ring takes, left empty, so the fill is the white pill's size
    .padding(NyxDimensions.buttonRingInset)
  }
}

#Preview("FlatButton") {
  VStack(spacing: NyxDimensions.spacingMedium) {
    FlatButton(L10n.string(.welcomeSetUp), size: .large) {}
    FlatButton(L10n.string(.welcomeSetUp), size: .medium, enabled: false) {}
    FlatButton(L10n.string(.biometricsButtonAllow), size: .small, fillsWidth: true) {}
  }
  .padding(NyxDimensions.contentPaddingHorizontal)
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
