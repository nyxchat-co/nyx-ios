import SwiftUI

/// A linear gradient of `Color.kt`, as Compose's `Brush.linearGradient` paints it: evenly spaced
/// stops along the line from `start` to `end`, which are given as fractions of the width and the
/// height of the shape the gradient fills.
///
/// Compose reads `Float.POSITIVE_INFINITY` as the far edge of the shape, so `Offset.Zero` to
/// `Offset(Float.POSITIVE_INFINITY, Float.POSITIVE_INFINITY)` runs from the top left to the bottom
/// right corner, as `GlassStyle`'s gradients do.
public struct NyxGradient: Hashable, Sendable {
  /// A point of the filled shape as a fraction of its width (`x`) and its height (`y`).
  public struct Point: Hashable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
      self.x = x
      self.y = y
    }
  }

  public let colors: [NyxColor]
  public let start: Point
  public let end: Point

  public init(colors: [NyxColor], start: Point, end: Point) {
    self.colors = colors
    self.start = start
    self.end = end
  }

  /// The gradient with every colour drawn at `alpha` times its own, as the `alpha` of
  /// `Modifier.background(brush, shape, alpha)` draws a brush.
  public func opacity(_ alpha: Double) -> LinearGradient {
    LinearGradient(
      colors: colors.map { $0.color.opacity(alpha) },
      startPoint: UnitPoint(x: start.x, y: start.y),
      endPoint: UnitPoint(x: end.x, y: end.y)
    )
  }

  /// The gradient as SwiftUI's.
  public var linearGradient: LinearGradient {
    opacity(1)
  }
}

extension NyxGradient: ShapeStyle {
  public func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
    linearGradient
  }
}
