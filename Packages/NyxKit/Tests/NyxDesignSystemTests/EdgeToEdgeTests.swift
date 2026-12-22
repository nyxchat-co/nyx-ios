import CoreGraphics
import Testing

@testable import NyxDesignSystem

/// The spacings Android measures from the screen's edges, as it draws edge to edge, and iOS from
/// the safe area, which the welcome and login screens share.
struct EdgeToEdgeTests {
  @Test(
    "should place a spacing where Android's sits, measured from the screen's edge",
    arguments: [
      // A screen with no inset, a 20-point status bar, the 34-point home indicator
      (CGFloat(53), CGFloat(0), CGFloat(53)), (53, 20, 33), (80, 34, 46), (80, 0, 80),
      // The status bar of an iPhone with a Dynamic Island is taller than Android's space
      (53, 62, 0), (53, 53, 0),
    ] as [(CGFloat, CGFloat, CGFloat)])
  func spacing(android: CGFloat, inset: CGFloat, expected: CGFloat) {
    #expect(EdgeToEdge.spacing(fromScreenEdge: android, safeAreaInset: inset) == expected)
  }
}

/// The blur behind a modal: Compose's 20 dp blur, as Skia's sigma, back in points.
struct ModalBlurTests {
  @Test(
    "should blur by Skia's sigma of a 20-point radius, in points",
    arguments: [
      (CGFloat(1), CGFloat(0.57735 * 20 + 0.5)), (2, 0.57735 * 20 + 0.25),
      (3, 0.57735 * 20 + 0.5 / 3),
    ] as [(CGFloat, CGFloat)])
  func radius(displayScale: CGFloat, expected: CGFloat) {
    #expect(abs(ModalBlur.radius(displayScale: displayScale) - expected) < 1e-9)
  }

  @Test("should match the sigma the glows of the design system take")
  @MainActor
  func matchesGlowSigma() {
    for scale in [CGFloat(1), 2, 3] {
      let glow = GlowCheckmark.sigma(forBlurRadius: 20 * scale) / scale
      #expect(abs(ModalBlur.radius(displayScale: scale) - glow) < 1e-9)
    }
  }

  @Test("should read a scale under 1 as 1")
  func smallScale() {
    #expect(ModalBlur.radius(displayScale: 0) == ModalBlur.radius(displayScale: 1))
  }
}
