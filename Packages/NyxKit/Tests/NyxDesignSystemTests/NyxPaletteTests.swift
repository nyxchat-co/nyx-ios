import Foundation
import Testing

@testable import NyxDesignSystem

/// The two palettes: the dark one is what the app was drawn with before there was a light mode,
/// and both read to WCAG AA on what they sit on (4.5:1 for text, 3:1 for icons and large text).
/// The port of nyx-android's `NyxColorsTest`.
struct NyxPaletteTests {
  private let dark = NyxPalette.dark
  private let light = NyxPalette.light

  /// The literals the screens spelled out before they took them from the theme, typed by hand.
  @Test("the dark palette holds the colours the app was drawn with")
  func darkHoldsTheOldColours() {
    func argbs(_ colors: [NyxColor]) -> [UInt32] { colors.map(\.argb) }

    #expect(dark.background.argb == 0xFF09_0C10)
    #expect(dark.content.argb == 0xFFFF_FFFF)
    #expect(dark.contentSecondary.argb == 0xBFFF_FFFF)
    #expect(dark.contentHint.argb == 0x80FF_FFFF)
    #expect(dark.onContent.argb == 0xFF09_0C10)
    #expect(dark.accent.argb == 0xFF80_AAFF)
    #expect(argbs(dark.accentStops) == [0x4080_AAFF, 0x4085_A5FF, 0x408C_B6FF])
    #expect(argbs(dark.glassRimStops) == [0x66FF_FFFF, 0x1AFF_FFFF, 0x00FF_FFFF, 0x26FF_FFFF])
    #expect(dark.scrim.argb == 0x8009_0C10)
    #expect(dark.sheetGlass.argb == 0x8012_1821)
    #expect(dark.sheetGlassStrong.argb == 0x801C_2531)
    #expect(dark.actionBar.argb == 0xF212_1821)
    #expect(dark.placeholder.argb == 0xFF2A_2D3A)
    #expect(dark.errorText.argb == 0xFFEF_4444)
    #expect(dark.errorTextSoft.argb == 0xFFFF_8A80)
    #expect(dark.danger.argb == 0xFFE2_2B1F)
    #expect(dark.onlineGreen.argb == 0xFF84_D25D)
    #expect(dark.groupAccent.argb == 0xFF85_FFB0)
    #expect(dark.pastelBlue.argb == 0xFF85_ADFF)
    #expect(dark.onPastel.argb == 0xFF09_0C10)
    #expect(dark.pinIdle.argb == 0xFF4B_5563)
    #expect(dark.bannerError.argb == 0x40D9_6463)
    #expect(dark.bannerWarning.argb == 0x40FF_C107)
    #expect(dark.bannerUpdate.argb == 0xFF2F_5BD9)
    #expect(dark.onSolid.argb == 0xFFFF_FFFF)
    #expect(dark.mist.argb == 0xFF80_AAFF)
    #expect(argbs(dark.glowStops) == [0xFF80_AAFF, 0xFF85_A5FF, 0xFF80_B4FF])
    #expect(dark.mediaScrim.argb == 0xFF00_0000)
    #expect(dark.onMedia.argb == 0xFFFF_FFFF)
    #expect(dark.shadow.argb == 0xFF00_0000)
    #expect(dark.paper.argb == 0xFFFF_FFFF)
    #expect(
      argbs(dark.avatarPalette) == [
        0xFF4A_6FB0, 0xFF2F_4087,
        0xFF7B_5CBF, 0xFF3B_2C6B,
        0xFF53_6AC2, 0xFF52_2E41,
        0xFF28_8090, 0xFF1D_3A5C,
        0xFFB2_4F68, 0xFF55_2F3D,
        0xFFAF_5F35, 0xFF5A_2A36,
        0xFF4D_796B, 0xFF2E_4152,
        0xFFA2_4C94, 0xFF43_285E,
        0xFF84_6C45, 0xFF55_3D2F,
        0xFF2E_8560, 0xFF1B_4348,
        0xFF62_774B, 0xFF34_594D,
        0xFF8C_7120, 0xFF4F_3A1C,
        0xFF91_637A, 0xFF2F_3D55,
        0xFF6E_737C, 0xFF33_373F,
        0xFF5B_7389, 0xFF3D_5C93,
        0xFF5A_7F22, 0xFF2A_4A1C,
      ])
  }

  @Test("white initials read on every gradient of the avatar palette across the whole tile")
  func initialsOnAvatarGradients() {
    let colors = dark.avatarPalette
    #expect(colors.count == 2 * AvatarGradient.pairs)
    for pair in 0..<(colors.count / 2) {
      for step in 0...16 {
        let t = Double(step) / 16
        let (a, b) = (colors[2 * pair], colors[2 * pair + 1])
        func channel(_ from: UInt8, _ to: UInt8) -> UInt32 {
          UInt32((Double(from) + (Double(to) - Double(from)) * t).rounded())
        }
        let mixed = NyxColor(
          argb: 0xFF00_0000 | channel(a.red, b.red) << 16 | channel(a.green, b.green) << 8
            | channel(a.blue, b.blue))
        Self.expectContrast("pair \(pair) at \(step)/16", dark.onAvatar, on: mixed, atLeast: 4.5)
      }
    }
  }

  @Test("the two palettes are told apart by what a person sees")
  func toldApart() {
    #expect(dark.isDark)
    #expect(!light.isDark)
    #expect(Self.luminance(light.background) > Self.luminance(dark.background))
    #expect(Self.luminance(light.content) < Self.luminance(dark.content))
  }

  @Test("text reads on the background", arguments: [PaletteCase.dark, .light])
  func textOnTheBackground(_ testCase: PaletteCase) {
    let p = testCase.palette
    for (name, color) in [
      ("content", p.content), ("contentSecondary", p.contentSecondary),
      ("contentHint", p.contentHint), ("errorText", p.errorText),
      ("errorTextSoft", p.errorTextSoft),
      ("onlineGreen", p.onlineGreen), ("groupAccent", p.groupAccent),
    ] {
      Self.expectContrast(name, color, on: p.background, atLeast: 4.5)
    }
  }

  @Test("icons and the accent read on the background", arguments: [PaletteCase.dark, .light])
  func iconsOnTheBackground(_ testCase: PaletteCase) {
    let p = testCase.palette
    Self.expectContrast("accent", p.accent, on: p.background, atLeast: 3)
    Self.expectContrast("danger", p.danger, on: p.background, atLeast: 3)
    Self.expectContrast(
      "content over placeholder", p.content.copy(alpha: 0.7), on: p.placeholder, atLeast: 3)
  }

  @Test("an empty PIN cell shows in the light palette, and as the dark one drew it before")
  func pinIdle() {
    // The dark grey is kept as it was (2.6:1); an empty cell is told from a filled one by its fill
    Self.expectContrast("light pinIdle", light.pinIdle, on: light.background, atLeast: 3)
    Self.expectContrast("dark pinIdle", dark.pinIdle, on: dark.background, atLeast: 2.5)
  }

  @Test("text on a filled control reads", arguments: [PaletteCase.dark, .light])
  func textOnAFilledControl(_ testCase: PaletteCase) {
    let p = testCase.palette
    Self.expectContrast("onContent on content", p.onContent, on: p.content, atLeast: 4.5)
    Self.expectContrast("onSolid on bannerUpdate", p.onSolid, on: p.bannerUpdate, atLeast: 4.5)
    Self.expectContrast("onSolid on danger", p.onSolid, on: p.danger, atLeast: 4.5)
    Self.expectContrast("onPastel on pastelBlue", p.onPastel, on: p.pastelBlue, atLeast: 4.5)
  }

  @Test(
    "text reads on the translucent surfaces over the background",
    arguments: [PaletteCase.dark, .light])
  func textOnTranslucentSurfaces(_ testCase: PaletteCase) {
    let p = testCase.palette
    for (index, stop) in p.accentStops.enumerated() {
      Self.expectContrast(
        "content on accent stop \(index)", p.content, on: stop, over: p.background)
    }
    for (name, surface) in [
      ("sheetGlass", p.sheetGlass), ("sheetGlassStrong", p.sheetGlassStrong),
      ("actionBar", p.actionBar), ("bannerError", p.bannerError),
      ("bannerWarning", p.bannerWarning),
    ] {
      Self.expectContrast("content on \(name)", p.content, on: surface, over: p.background)
    }
  }

  @Test("the picture overlay stays one colour whatever the palette")
  func pictureOverlay() {
    #expect(dark.mediaScrim == light.mediaScrim)
    #expect(dark.onMedia == light.onMedia)
    #expect(dark.paper == light.paper)
    #expect(dark.avatarPalette == light.avatarPalette)
    #expect(dark.onAvatar == light.onAvatar)
  }

  private static func expectContrast(
    _ what: String, _ foreground: NyxColor, on background: NyxColor, atLeast minimum: Double,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let ratio = contrast(foreground.compositeOver(background), background)
    #expect(
      ratio >= minimum, "\(what) is \(ratio):1, below \(minimum):1", sourceLocation: sourceLocation)
  }

  /// `foreground` on `surface`, which itself lies over `page`.
  private static func expectContrast(
    _ what: String, _ foreground: NyxColor, on surface: NyxColor, over page: NyxColor,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    expectContrast(
      what, foreground, on: surface.compositeOver(page), atLeast: 4.5,
      sourceLocation: sourceLocation)
  }

  private static func contrast(_ a: NyxColor, _ b: NyxColor) -> Double {
    let (la, lb) = (luminance(a), luminance(b))
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
  }

  private static func luminance(_ color: NyxColor) -> Double {
    func linear(_ channel: UInt8) -> Double {
      let value = Double(channel) / 255
      return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
  }
}
