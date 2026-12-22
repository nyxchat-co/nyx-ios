import NyxDesignSystem
import SwiftUI

/// The avatar of the welcome carousel's mock messages (`res/drawable/anonymous_avatar.xml`): in a
/// 70 by 70 viewport, a grid of four faint lines, and a rounded square of faint fill crossed by
/// faint diagonal lines clipped to it. Decorative.
struct AnonymousAvatar: View {
  @Environment(\.nyxTheme) private var theme
  /// The drawable's viewport side.
  static let viewportSide: CGFloat = .ui(70)
  /// The stroke of every line, 0.5 units of the content colour at 0.15.
  static let lineWidth: CGFloat = 0.5
  /// The square, 11 to 59 on both axes with corners of 16, in the content colour at 0.05.
  static let square = CGRect(x: 11, y: 11, width: 48, height: 48)
  static let squareCornerRadius: CGFloat = .ui(16)

  /// The grid lines, from and to.
  static let gridLines: [(CGPoint, CGPoint)] = [
    (CGPoint(x: 7, y: 0), CGPoint(x: 7, y: 70)),
    (CGPoint(x: 63, y: 0), CGPoint(x: 63, y: 70)),
    (CGPoint(x: 0, y: 6), CGPoint(x: 70, y: 6)),
    (CGPoint(x: 0, y: 64), CGPoint(x: 70, y: 64)),
  ]

  /// The diagonal lines inside the square, from and to.
  static let diagonals: [(CGPoint, CGPoint)] = [
    (CGPoint(x: 69.7695, y: 1.05859), CGPoint(x: -0.941145, y: 71.7693)),
    (CGPoint(x: 72.5986, y: 3.88721), CGPoint(x: 1.88796, y: 74.5979)),
    (CGPoint(x: 75.4268, y: 6.71582), CGPoint(x: 4.71608, y: 77.4265)),
    (CGPoint(x: 78.2549, y: 9.54395), CGPoint(x: 7.54421, y: 80.2546)),
    (CGPoint(x: 81.083, y: 12.3726), CGPoint(x: 10.3723, y: 83.0832)),
    (CGPoint(x: 83.9121, y: 15.2012), CGPoint(x: 13.2014, y: 85.9118)),
    (CGPoint(x: 86.7402, y: 18.0293), CGPoint(x: 16.0296, y: 88.74)),
    (CGPoint(x: 89.5684, y: 20.8579), CGPoint(x: 18.8577, y: 91.5686)),
    (CGPoint(x: 47.1426, y: -21.5688), CGPoint(x: -23.5681, y: 49.1418)),
    (CGPoint(x: 49.9707, y: -18.7402), CGPoint(x: -20.74, y: 51.9704)),
    (CGPoint(x: 52.7988, y: -15.9116), CGPoint(x: -17.9118, y: 54.7991)),
    (CGPoint(x: 55.6279, y: -13.0835), CGPoint(x: -15.0827, y: 57.6272)),
    (CGPoint(x: 58.4561, y: -10.2549), CGPoint(x: -12.2546, y: 60.4558)),
    (CGPoint(x: 61.2842, y: -7.42627), CGPoint(x: -9.4265, y: 63.2844)),
    (CGPoint(x: 64.1133, y: -4.59814), CGPoint(x: -6.59739, y: 66.1125)),
    (CGPoint(x: 66.9414, y: -1.76953), CGPoint(x: -3.76927, y: 68.9411)),
  ]

  var body: some View {
    let side = Self.viewportSide
    let lineColor = theme.colors.content.copy(alpha: 0.15).color
    let lineWidth = Self.lineWidth
    let gridLines = Self.gridLines
    let diagonals = Self.diagonals
    let square = Path(
      roundedRect: Self.square, cornerRadius: Self.squareCornerRadius, style: .circular)
    let squareColor = theme.colors.content.copy(alpha: 0.05).color
    Canvas { context, size in
      let scale = min(size.width, size.height) / side
      context.translateBy(
        x: (size.width - side * scale) / 2,
        y: (size.height - side * scale) / 2
      )
      context.scaleBy(x: scale, y: scale)

      // Each line is its own path, as in the drawable, so the lines' alpha adds up where they
      // cross.
      func stroke(_ line: (CGPoint, CGPoint), in context: GraphicsContext) {
        var path = Path()
        path.move(to: line.0)
        path.addLine(to: line.1)
        context.stroke(path, with: .color(lineColor), lineWidth: lineWidth)
      }

      for line in gridLines { stroke(line, in: context) }

      context.fill(square, with: .color(squareColor))

      var clipped = context
      clipped.clip(to: square)
      for line in diagonals { stroke(line, in: clipped) }
    }
    .accessibilityHidden(true)
  }
}
