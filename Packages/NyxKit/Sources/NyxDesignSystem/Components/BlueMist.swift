import SwiftUI

/// The soft blue glow behind the lock screen's logo: a rounded rectangle of
/// the theme's `mist` at `alpha`, `width` by `height`, blurred by `blurRadius` so far that it reads as a mist.
/// It is decoration only, so VoiceOver skips it.
public struct BlueMist: View {
  let width: CGFloat
  let height: CGFloat
  let alpha: Float
  let blurRadius: CGFloat
  let cornerRadius: CGFloat

  @Environment(\.nyxTheme) private var theme
  @Environment(\.displayScale) private var displayScale

  /// The defaults are `BlueMist.kt`'s: 185 by 60, the mist at 0.3, a blur radius of 75 and corners
  /// of 50.
  public init(
    width: CGFloat = .ui(185),
    height: CGFloat = .ui(60),
    alpha: Float = 0.3,
    blurRadius: CGFloat = .ui(75),
    cornerRadius: CGFloat = .ui(50)
  ) {
    self.width = width
    self.height = height
    self.alpha = alpha
    self.blurRadius = blurRadius
    self.cornerRadius = cornerRadius
  }

  public var body: some View {
    RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
      .fill(theme.colors.mist.copy(alpha: alpha))
      .frame(width: width, height: height)
      // A BlurMaskFilter of blurRadius.toPx() pixels, as Skia's sigma, back in points.
      .blur(
        radius: GlowCheckmark.sigma(forBlurRadius: blurRadius * displayScale) / displayScale
      )
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

#Preview("BlueMist") {
  BlueMist()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(NyxPalette.dark.background)
    .nyxTheme()
}
