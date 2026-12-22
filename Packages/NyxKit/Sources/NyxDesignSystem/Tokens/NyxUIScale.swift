import CoreGraphics

/// The size of the whole interface on iOS against Android's.
///
/// Android and iOS share the numbers of `Dimensions.kt` and `Type.kt`, but an iPhone is wider in
/// points than an Android phone is in dp, so the same numbers fill less of its screen. Every
/// token, and every size a screen writes out, is multiplied by `factor`; Dynamic Type scales text
/// further on top. Hairline borders keep their width.
public enum NyxUIScale {
  /// The one knob: 1 draws Android's numbers as they are.
  public static let factor: CGFloat = 1.12
}

extension CGFloat {
  /// `points`, a size in Android's dp or sp, times `NyxUIScale.factor`.
  public static func ui(_ points: CGFloat) -> CGFloat {
    points * NyxUIScale.factor
  }
}
