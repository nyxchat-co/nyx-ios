import SwiftUI
import UIKit

/// An sRGB colour with alpha, held as Android holds it: one 32-bit ARGB value, 8 bits a channel.
///
/// It is a `ShapeStyle`, so it fills and strokes directly (`.foregroundStyle(NyxColors.white)`);
/// `color` and `uiColor` give it to the APIs that take a `Color` or a `UIColor`.
public struct NyxColor: Hashable, Sendable, ShapeStyle {
  /// The colour as `0xAARRGGBB`, the value Android's `Color(0xAARRGGBB)` takes.
  public let argb: UInt32

  public init(argb: UInt32) {
    self.argb = argb
  }

  public static let transparent = NyxColor(argb: 0)

  /// The alpha channel, 0 transparent to 255 opaque.
  public var alpha: UInt8 { UInt8(truncatingIfNeeded: argb >> 24) }
  public var red: UInt8 { UInt8(truncatingIfNeeded: argb >> 16) }
  public var green: UInt8 { UInt8(truncatingIfNeeded: argb >> 8) }
  public var blue: UInt8 { UInt8(truncatingIfNeeded: argb) }

  /// The colour in the sRGB colour space.
  public var color: Color {
    Color(
      .sRGB,
      red: Self.fraction(red),
      green: Self.fraction(green),
      blue: Self.fraction(blue),
      opacity: Self.fraction(alpha)
    )
  }

  /// The colour in the sRGB colour space.
  public var uiColor: UIColor {
    UIColor(
      red: Self.fraction(red),
      green: Self.fraction(green),
      blue: Self.fraction(blue),
      alpha: Self.fraction(alpha)
    )
  }

  public func resolve(in environment: EnvironmentValues) -> Color {
    color
  }

  private static func fraction(_ channel: UInt8) -> Double {
    Double(channel) / 255
  }
}
