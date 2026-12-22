import SwiftUI

/// Compose's animation specs as SwiftUI animations, so a component moves with the duration and the
/// curve its Kotlin source asks for.
enum ComposeMotion {
  /// Compose's `tween(durationMillis, delayMillis)` with its default easing,
  /// `FastOutSlowInEasing`, which is `CubicBezierEasing(0.4f, 0.0f, 0.2f, 1.0f)`.
  static func tween(durationMillis: Int = 300, delayMillis: Int = 0) -> Animation {
    Animation.timingCurve(0.4, 0, 0.2, 1, duration: seconds(durationMillis))
      .delay(seconds(delayMillis))
  }

  /// The fade in of a pressed ripple: `RippleAnimation`'s `FadeInDuration` of 75 ms, linear
  /// (`androidx.compose.material.ripple`).
  static let pressIn = Animation.linear(duration: 0.075)

  /// The fade out of a released ripple: `RippleAnimation`'s `FadeOutDuration` of 150 ms, linear.
  static let pressOut = Animation.linear(duration: 0.15)

  /// The opacity of a pressed ripple: Material 3's `RippleDefaults.RippleAlpha.pressedAlpha`,
  /// `StateTokens.PressedStateLayerOpacity`. The ripple replaces its colour's alpha with it.
  static let pressedAlpha: Float = 0.1

  /// How long a press lasts before it is a long press: Android's
  /// `ViewConfiguration.getLongPressTimeout()`, 400 ms, which Compose's `combinedClickable` reads.
  static let longPressDuration: Double = 0.4

  private static func seconds(_ millis: Int) -> Double {
    Double(millis) / 1000
  }
}
