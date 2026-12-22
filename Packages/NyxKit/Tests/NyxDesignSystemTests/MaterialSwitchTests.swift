import SwiftUI
import Testing

@testable import NyxDesignSystem

/// `MaterialSwitch` against Material 3 1.4's `Switch`: the sizes and offsets of `SwitchTokens` and
/// `ThumbNode`, the default colours of `SwitchDefaults.colors()` over the app's dark scheme, and
/// Compose's `compositeOver`, whose expected values are worked out by hand from Compose's formula.
@MainActor
struct MaterialSwitchTests {
  private let scheme = NyxTheme.dark.colorScheme
  private let blue = NyxColor(argb: 0xFF2E_63C8)

  @Test("the track is 52 by 32 points with a 2 point outline")
  func trackSize() {
    #expect(MaterialSwitch.trackWidth == .ui(52))
    #expect(MaterialSwitch.trackHeight == .ui(32))
    #expect(MaterialSwitch.outlineWidth == 2)
  }

  @Test("the thumb is 16 points, 8 from the leading edge, off, and 24 points, 4 from the end, on")
  func thumbGeometry() {
    func isPoints(_ value: CGFloat, _ points: CGFloat) -> Bool { abs(value - .ui(points)) < 0.001 }
    #expect(isPoints(MaterialSwitch.thumbSize(checked: false), 16))
    #expect(isPoints(MaterialSwitch.thumbOffset(checked: false), 8))
    #expect(isPoints(MaterialSwitch.thumbSize(checked: true), 24))
    #expect(isPoints(MaterialSwitch.thumbOffset(checked: true), 24))
    #expect(
      isPoints(
        MaterialSwitch.thumbOffset(checked: true) + MaterialSwitch.thumbSize(checked: true), 48))
  }

  @Test("the thumb moves with the standard fast spatial spring")
  func thumbSpring() {
    #expect(MaterialSwitch.thumbSpring.stiffness == 1400)
    #expect(abs(MaterialSwitch.thumbSpring.dampingRatio - 0.9) < 0.0001)
  }

  @Test("the enabled defaults are the theme's background, onBackground, outline and container")
  func enabledDefaults() {
    let colors = MaterialSwitchColors(scheme: scheme)

    #expect(colors.thumb(enabled: true, checked: true) == scheme.background)
    #expect(colors.track(enabled: true, checked: true) == scheme.onBackground)
    #expect(colors.border(enabled: true, checked: true) == ComposeColors.transparent)
    #expect(colors.thumb(enabled: true, checked: false) == scheme.outline)
    #expect(colors.track(enabled: true, checked: false) == scheme.surfaceContainerHighest)
    #expect(colors.border(enabled: true, checked: false) == scheme.outline)
  }

  @Test("the disabled colours are composited over the surface")
  func disabledDefaults() {
    let colors = MaterialSwitchColors(scheme: scheme)

    #expect(colors.thumb(enabled: false, checked: true) == NyxColor(argb: 0xFF09_0C10))
    #expect(colors.track(enabled: false, checked: true) == NyxColor(argb: 0xFF27_2A2D))
    #expect(colors.border(enabled: false, checked: true) == ComposeColors.transparent)
    #expect(colors.thumb(enabled: false, checked: false) == NyxColor(argb: 0xFF67_686B))
    #expect(colors.track(enabled: false, checked: false) == NyxColor(argb: 0xFF0C_0F13))
    #expect(colors.border(enabled: false, checked: false) == NyxColor(argb: 0xFF27_2A2D))
  }

  @Test("the colours a caller passes take the place of the enabled defaults only")
  func overrides() {
    let thumb = NyxPalette.dark.content.copy(alpha: 0.75)
    let colors = MaterialSwitchColors(
      scheme: scheme, checkedThumb: NyxPalette.dark.content, checkedTrack: blue,
      uncheckedThumb: thumb, uncheckedTrack: NyxPalette.dark.content.copy(alpha: 0.05),
      uncheckedBorder: NyxPalette.dark.content.copy(alpha: 0.15))

    #expect(colors.thumb(enabled: false, checked: false) == NyxColor(argb: 0xFF67_686B))
    #expect(colors.thumb(enabled: true, checked: false) == NyxColor(argb: 0xBFFF_FFFF))
    #expect(colors.track(enabled: true, checked: false) == NyxColor(argb: 0x0DFF_FFFF))
    #expect(colors.border(enabled: true, checked: false) == NyxColor(argb: 0x26FF_FFFF))
  }

  @Test("compositeOver blends source over the background as Compose does")
  func compositeOver() {
    let black = NyxColor(argb: 0xFF00_0000)
    #expect(
      NyxPalette.dark.content.copy(alpha: 0.38).compositeOver(NyxPalette.dark.background)
        == NyxColor(argb: 0xFF67_686B))
    #expect(
      blue.copy(alpha: 0.5).compositeOver(black.copy(alpha: 0.5)) == NyxColor(argb: 0xC01F_4286))
    #expect(
      NyxPalette.dark.content.copy(alpha: 0.5).compositeOver(ComposeColors.transparent)
        == NyxColor(argb: 0x80FF_FFFF))
    #expect(ComposeColors.transparent.compositeOver(ComposeColors.transparent).argb == 0)
    #expect(blue.compositeOver(NyxPalette.dark.content) == blue)
  }
}
