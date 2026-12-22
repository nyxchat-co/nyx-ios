import NyxDesignSystem
import SwiftUI

/// The glass card of the whistle screens: `onSurface` at `fillAlpha` behind the content, in
/// `shape`, with a hairline of `onSurface` at `WhistleDefaults.borderAlpha`. Android repeats it
/// inline in each card (`OrgListItem`, `ExternalLinkRow` and the form's cards); the message field
/// takes the brighter `WhistleDefaults.fieldAlpha` wash.
struct WhistleGlassCard: ViewModifier {
  /// The card's two colours.
  struct Colors: Hashable {
    let fill: NyxColor
    let border: NyxColor
  }

  /// The cards' shape, which a tappable card also hit-tests and presses in.
  static let shape = RoundedRectangle(
    cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)

  var fillAlpha: Float = WhistleDefaults.surfaceAlpha

  @Environment(\.nyxTheme) private var theme

  func body(content: Content) -> some View {
    let colors = Self.colors(fillAlpha: fillAlpha, in: theme.colorScheme)
    content
      .background(colors.fill, in: Self.shape)
      .overlay {
        Self.shape.strokeBorder(colors.border.color, lineWidth: NyxDimensions.borderWidthThin)
      }
  }

  /// The card's fill at `fillAlpha` and its hairline, in `scheme`.
  static func colors(fillAlpha: Float, in scheme: NyxColorScheme) -> Colors {
    Colors(
      fill: scheme.onSurface.copy(alpha: fillAlpha),
      border: scheme.onSurface.copy(alpha: WhistleDefaults.borderAlpha))
  }
}

extension View {
  /// Draws the whistle screens' glass card behind this view (`WhistleGlassCard`).
  func whistleGlassCard(fillAlpha: Float = WhistleDefaults.surfaceAlpha) -> some View {
    modifier(WhistleGlassCard(fillAlpha: fillAlpha))
  }
}
