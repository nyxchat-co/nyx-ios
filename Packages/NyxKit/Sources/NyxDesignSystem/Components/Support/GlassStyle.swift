import SwiftUI

/// The measures of the glass the primitives in `Glass.swift` draw.
enum GlassStyle {
  /// The width of the border, 0.5 dp.
  static let borderWidth: CGFloat = 0.5

  /// A gradient through `colors` from the left to the right edge, as Compose's
  /// `Brush.horizontalGradient`.
  static func horizontal(_ colors: [NyxColor]) -> LinearGradient {
    LinearGradient(
      colors: colors.map(\.color),
      startPoint: UnitPoint(x: 0, y: 0.5),
      endPoint: UnitPoint(x: 1, y: 0.5)
    )
  }
}
