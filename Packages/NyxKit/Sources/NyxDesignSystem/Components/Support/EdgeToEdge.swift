import SwiftUI

/// The spacings of a screen ported from Android, which draws edge to edge: its spacers at the top
/// and the bottom of a screen are measured from the screen's edge, so its "status bar space"
/// includes the status bar, where a SwiftUI screen lays its content out inside the safe area.
public enum EdgeToEdge {
  /// The part of `spacing`, measured from the screen's edge as Android measures it, that falls
  /// inside a safe area whose inset at that edge is `inset`. An inset larger than the spacing (the
  /// status bar of an iPhone with a Dynamic Island is 54 to 62 points) leaves nothing, as the
  /// content stays out of the status bar; the content then sits `inset - spacing` further in than
  /// Android's, as parity.md says.
  public static func spacing(fromScreenEdge spacing: CGFloat, safeAreaInset inset: CGFloat)
    -> CGFloat
  {
    max(0, spacing - inset)
  }
}

/// The blur behind a modal on the onboarding and login screens, Compose's `Modifier.blur(20.dp)`:
/// a blur of radius 20 points is a Gaussian of sigma 0.57735 × 20 + 0.5 pixels (Skia's
/// `ConvertRadiusToSigma`), which SwiftUI's `blur(radius:)` takes in points.
public enum ModalBlur {
  /// The `blur(radius:)` of a 20-point Compose blur on a screen of `displayScale`.
  public static func radius(displayScale: CGFloat) -> CGFloat {
    0.57735 * 20 + 0.5 / max(displayScale, 1)
  }

  /// The blur of Haze's 20-dp `HazeStyle` behind the app-wide sheets: its radius is the Gaussian
  /// sigma itself, as `RenderEffect.createBlurEffect` takes it.
  public static let hazeRadius: CGFloat = 20
}
