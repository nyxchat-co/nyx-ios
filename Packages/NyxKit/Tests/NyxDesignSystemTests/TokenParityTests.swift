import CoreText
import Foundation
import SwiftUI
import Testing
import UIKit

@testable import NyxDesignSystem

/// Checks every Swift token against `Resources/android-tokens.json`, the snapshot of the
/// nyx-android theme that `scripts/tokens/gen_tokens.py` writes beside the tokens: every colour,
/// dimension, text style and colour scheme slot of the snapshot has a Swift token of the same
/// value, and every bundled font registers and resolves by its PostScript name.
///
/// The script writes the snapshot and the tokens in the same run, from the same parse, so the
/// snapshot catches a hand edit of a generated file but not a declaration the script reads wrongly.
/// The G-TOKENS gate (`python3 scripts/tokens/gen_tokens.py --check`) checks that both are up to
/// date with nyx-android. `scripts/tokens/test_gen_tokens.py` checks the parser against values
/// typed by hand, and `literalValues()` below checks a few tokens the same way.
struct TokenParityTests {
  private let android: AndroidTokens

  init() throws {
    let url = try #require(Bundle.module.url(forResource: "android-tokens", withExtension: "json"))
    android = try JSONDecoder().decode(AndroidTokens.self, from: Data(contentsOf: url))
  }

  @Test("every colour of the Color.kt snapshot has a token of the same ARGB value")
  func colors() {
    #expect(!android.colors.isEmpty)
    #expect(NyxColors.all.map(\.android) == android.colors.map(\.name))
    #expect(NyxColors.all.map(\.color.argb) == android.colors.map(\.argb.value))
  }

  @Test(
    "every field of a palette in the NyxColors.kt snapshot has the colours of the same ARGB values",
    arguments: [PaletteCase.dark, PaletteCase.light]
  )
  func palettes(_ testCase: PaletteCase) {
    let fields = android.palettes[testCase.key] ?? []
    #expect(!fields.isEmpty)
    #expect(fields.compactMap { $0.flag }.first == testCase.palette.isDark)
    let colors = fields.filter { $0.flag == nil }
    #expect(testCase.palette.colors.map(\.android) == colors.map(\.name))
    #expect(testCase.palette.colors.map { $0.colors.map(\.argb) } == colors.map(\.values))
  }

  @Test(
    "every dimension of the Dimensions.kt snapshot, and each iOS-only one, has a token of its value times the UI scale, a hairline its value"
  )
  func dimensions() {
    #expect(!android.dimensions.isEmpty)
    #expect(NyxDimensions.all.map(\.android) == android.dimensions.map(\.name))
    #expect(
      NyxDimensions.all.map { Double($0.value) }
        == android.dimensions.map { $0.unscaled == true ? $0.dp : ui($0.dp) })
    #expect(
      android.dimensions.filter { $0.unscaled == true }.map(\.name) == [
        "borderWidthThin", "borderWidthMedium", "borderWidthThick",
      ])
  }

  @Test(
    "a dimension that is not Android's says why: an override differs from Android, an iOS-only one has no Android name"
  )
  func dimensionsThatDifferSayWhy() {
    let overridden = android.dimensions.filter { $0.androidDp != nil }
    let iosOnly = android.dimensions.filter { $0.iosOnly == true }

    #expect(!overridden.isEmpty && !iosOnly.isEmpty)
    #expect(overridden.allSatisfy { $0.androidDp != $0.dp && !($0.reason ?? "").isEmpty })
    #expect(iosOnly.allSatisfy { $0.androidDp == nil && !($0.reason ?? "").isEmpty })
    #expect(
      android.dimensions.filter { $0.androidDp == nil && $0.iosOnly == nil }.allSatisfy {
        $0.reason == nil
      })
  }

  @Test("every text size of the Type.kt snapshot has a token of its value times the UI scale")
  func textSizes() {
    #expect(!android.textSizes.isEmpty)
    #expect(NyxTypography.sizes.map(\.android) == android.textSizes.map(\.name))
    #expect(NyxTypography.sizes.map { Double($0.value) } == android.textSizes.map { ui($0.sp) })
  }

  @Test("a text size or style that is not Android's is larger than Android's and says why")
  func textThatDiffersSaysWhy() {
    let sizes = android.textSizes.filter { $0.androidSp != nil }
    let styles = android.textStyles.filter { $0.androidFontSize != nil }

    #expect(!sizes.isEmpty && !styles.isEmpty)
    #expect(sizes.allSatisfy { $0.androidSp! < $0.sp && !($0.reason ?? "").isEmpty })
    #expect(
      styles.allSatisfy {
        $0.androidFontSize! < $0.fontSize && $0.androidLineHeight! < $0.lineHeight
          && !($0.reason ?? "").isEmpty
      })
  }

  @Test("every text style of the Type.kt snapshot has a token of the same family, weight, metrics")
  func textStyles() {
    #expect(!android.textStyles.isEmpty)
    #expect(NyxTypography.all.map(\.android) == android.textStyles.map(\.name))
    for (token, style) in zip(NyxTypography.all.map(\.style), android.textStyles) {
      #expect(token.fontFamily.rawValue == style.fontFamily, "\(style.name)")
      #expect(token.fontWeight.value == style.fontWeight, "\(style.name)")
      #expect(Double(token.fontSize) == ui(style.fontSize), "\(style.name)")
      #expect(Double(token.lineHeight) == ui(style.lineHeight), "\(style.name)")
      #expect(Double(token.letterSpacing) == ui(style.letterSpacing), "\(style.name)")
    }
  }

  @Test("the bubble's text style is drawn at the size the composer types at")
  func bubbleTextMatchesTheComposer() {
    #expect(NyxTypography.chatMessageBody.fontSize == NyxTypography.chatTextSize)
    #expect(NyxTypography.chatTextSize == .ui(17))
    #expect(NyxTypography.chatMessageBody.lineHeight == .ui(22))
  }

  @Test("every font family of the Type.kt snapshot has its faces by weight, file, PostScript name")
  func fontFamilies() {
    #expect(NyxFontFamily.allCases.map(\.rawValue) == android.fontFamilies.map(\.name))
    for (family, expected) in zip(NyxFontFamily.allCases, android.fontFamilies) {
      #expect(family.faces.map(\.weight.value) == expected.faces.map(\.weight), "\(expected.name)")
      #expect(family.faces.map(\.fileName) == expected.faces.map(\.font), "\(expected.name)")
      #expect(
        family.faces.map(\.postScriptName) == expected.faces.map(\.postScriptName),
        "\(expected.name)"
      )
    }
  }

  @Test(
    "every slot of a colour scheme has the colour of the snapshot",
    arguments: [PaletteCase.dark, PaletteCase.light]
  )
  func colorScheme(_ testCase: PaletteCase) {
    let slots = android.colorSchemes[testCase.key] ?? []
    #expect(testCase.scheme.slots.map(\.name) == slots.map(\.slot))
    #expect(testCase.scheme.slots.map(\.color.argb) == slots.map(\.argb.value))
  }

  @Test(
    "the slots Theme.kt sets take the named colours of Color.kt or of the palette",
    arguments: [PaletteCase.dark, PaletteCase.light]
  )
  func colorSchemeColors(_ testCase: PaletteCase) {
    let shared = Dictionary(uniqueKeysWithValues: NyxColors.all.map { ($0.android, $0.color) })
    let palette = Dictionary(
      uniqueKeysWithValues: testCase.palette.colors.compactMap { name, colors in
        colors.count == 1 ? (name, colors[0]) : nil
      })
    let slots = Dictionary(uniqueKeysWithValues: testCase.scheme.slots.map { ($0.name, $0.color) })
    for slot in android.colorSchemes[testCase.key] ?? [] {
      guard let name = slot.color else { continue }
      let expected =
        name.hasPrefix("Nyx") ? palette[String(name.split(separator: ".").last!)] : shared[name]
      #expect(slots[slot.slot] == expected, "\(slot.slot) is \(name)")
    }
  }

  /// Values typed by hand from `Color.kt`, `Type.kt` and Material 3 1.4.0 `ColorDarkTokens`, so a
  /// value the script reads or types wrongly fails here although the snapshot agrees with it.
  @Test("a few tokens have the values of the Android sources, typed by hand")
  func literalValues() {
    #expect(NyxPalette.dark.background.argb == 0xFF09_0C10)
    #expect(NyxPalette.dark.accent.argb == 0xFF80_AAFF)
    #expect(NyxPalette.dark.errorText.argb == 0xFFEF_4444)
    #expect(NyxPalette.light.background.argb == 0xFFF7_F8FC)
    #expect(NyxPalette.light.content.argb == 0xFF09_0C10)
    #expect(NyxPalette.light.accent.argb == 0xFF2F_5BD9)
    #expect(NyxPalette.light.errorText.argb == 0xFFC6_2828)
    #expect(NyxPalette.light.contentHint.argb == 0x9E09_0C10)
    // `Brush.linearGradient(start = Offset.Zero, end = Offset(Float.POSITIVE_INFINITY, ...))`
    // runs from the top left to the bottom right corner of the shape it fills.
    #expect(
      NyxPalette.dark.accentBrush
        == NyxGradient(
          colors: [
            NyxColor(argb: 0x4080_AAFF), NyxColor(argb: 0x4085_A5FF), NyxColor(argb: 0x408C_B6FF),
          ],
          start: NyxGradient.Point(x: 0, y: 0),
          end: NyxGradient.Point(x: 1, y: 1)
        )
    )
    #expect(NyxTypography.chatTextSize == .ui(17))
    #expect(NyxTypography.chatMessageBody.fontSize == .ui(17))
    #expect(NyxTypography.chatMessageBody.lineHeight == .ui(22))
    #expect(NyxTypography.displayLarge.letterSpacing == .ui(-2.4))
    #expect(NyxTypography.titleMedium.letterSpacing == .ui(-0.8))
    #expect(NyxTypography.labelLarge.letterSpacing == .ui(-0.408))
    #expect(NyxTypography.labelLarge.fontWeight == .semiBold)
    #expect(NyxColorScheme.dark.surfaceTint == NyxPalette.dark.background)
    #expect(NyxColorScheme.light.surfaceTint == NyxPalette.light.background)
    #expect(NyxColorScheme.light.onPrimary == NyxPalette.light.onContent)
    #expect(NyxColorScheme.light.error == NyxPalette.light.errorText)
    #expect(NyxColorScheme.dark.onSurfaceVariant.argb == 0xBFFF_FFFF)
    #expect(NyxColorScheme.dark.error.argb == 0xFFEF_4444)
    #expect(NyxColorScheme.dark.errorContainer.argb == 0xFF37_171A)
    #expect(NyxColorScheme.dark.surfaceContainer.argb == 0xFF18_1B1E)
  }

  @Test("every bundled font is the Android one and registers under its PostScript name")
  func fontsRegister() throws {
    #expect(NyxFont.registerFonts() == [])
    #expect(NyxFontFace.bundled.map { $0.fileName + ".ttf" } == android.fonts.map(\.file))
    #expect(NyxFontFace.bundled.map(\.postScriptName) == android.fonts.map(\.postScriptName))
    #expect(NyxFontFace.bundled.map(\.weight.value) == android.fonts.map(\.weight))
    for font in android.fonts {
      let resolved = try #require(UIFont(name: font.postScriptName, size: 17), "\(font.file)")
      #expect(resolved.fontName == font.postScriptName)
    }
  }

  @Test("registering the fonts again succeeds")
  func fontsRegisterTwice() {
    #expect(NyxFont.registerFonts() == [])
    #expect(NyxFont.registerFonts() == [])
  }

  @Test("every text style resolves to its family's face")
  func textStyleFonts() {
    for (name, style) in NyxTypography.all {
      let font = NyxFont.uiFont(for: style)
      #expect(font.pointSize == style.fontSize, "\(name)")
      if let face = NyxFont.face(for: style.fontFamily, weight: style.fontWeight) {
        #expect(font.fontName == face.postScriptName, "\(name)")
      } else {
        #expect(style.fontFamily == .systemDefault, "\(name)")
        #expect(font.familyName == UIFont.systemFont(ofSize: 17).familyName, "\(name)")
      }
    }
  }

  @Test(
    "a weight picks the face Compose picks from the faces Type.kt declares",
    arguments: [
      FaceCase(.bricolageGrotesque, .thin, "BricolageGrotesque-Regular"),
      FaceCase(.bricolageGrotesque, .light, "BricolageGrotesque-Regular"),
      FaceCase(.bricolageGrotesque, .normal, "BricolageGrotesque-Regular"),
      FaceCase(.bricolageGrotesque, NyxFontWeight(450), "BricolageGrotesque-Medium"),
      FaceCase(.bricolageGrotesque, .medium, "BricolageGrotesque-Medium"),
      FaceCase(.bricolageGrotesque, .semiBold, "BricolageGrotesque-Medium"),
      FaceCase(.bricolageGrotesque, NyxFontWeight(650), "BricolageGrotesque-Medium"),
      FaceCase(.bricolageGrotesque, .bold, "BricolageGrotesque-Medium", syntheticBold: true),
      FaceCase(.bricolageGrotesque, .black, "BricolageGrotesque-Medium", syntheticBold: true),
      FaceCase(.inter, .light, "Inter18pt-Regular"),
      FaceCase(.inter, .medium, "Inter18pt-Regular"),
      FaceCase(.inter, NyxFontWeight(550), "Inter18pt-Regular"),
      FaceCase(.inter, .semiBold, "Inter18pt-Regular", syntheticBold: true),
      FaceCase(.inter, .bold, "Inter18pt-Regular", syntheticBold: true),
    ]
  )
  func faceMatching(_ testCase: FaceCase) throws {
    let face = try #require(NyxFont.face(for: testCase.family, weight: testCase.weight))
    #expect(face.postScriptName == testCase.postScriptName)
    #expect(NyxFont.isSyntheticBold(testCase.weight, over: face) == testCase.syntheticBold)
  }

  @Test("the system font has no bundled face")
  func systemFontFace() {
    #expect(NyxFont.face(for: .systemDefault, weight: .semiBold) == nil)
  }

  @Test("a weight Android emboldens synthetically draws the family's bold face")
  func syntheticBold() {
    var style = NyxTypography.titleMedium
    style.fontWeight = .bold
    let font = NyxFont.uiFont(for: style)
    #expect(font.fontDescriptor.symbolicTraits.contains(.traitBold))
    #expect(font.fontName == "BricolageGrotesque-Bold")
  }

  @Test("a weight less than 200 above its face draws that face as it is, as Android 9 and later do")
  func noSyntheticBold() {
    var style = NyxTypography.titleMedium
    style.fontWeight = .semiBold
    let font = NyxFont.uiFont(for: style)
    #expect(!font.fontDescriptor.symbolicTraits.contains(.traitBold))
    #expect(font.fontName == "BricolageGrotesque-Medium")
  }

  /// Line spacing only adds space, so these styles draw the font's taller line, not the line
  /// height Compose draws them with (docs/parity.md, text metrics). A new style below its font's
  /// line height fails here until it is added to the list and to that note.
  @Test("only displayLarge and displayMedium have a line height below their font's own")
  func lineHeightsBelowTheFont() {
    let tight = NyxTypography.all.filter { _, style in
      style.lineHeight < NyxFont.uiFont(for: style).lineHeight - 0.01
    }
    #expect(tight.map(\.android) == ["displayLarge", "displayMedium"])
    #expect(abs(NyxFont.uiFont(for: NyxTypography.displayLarge).lineHeight - .ui(57.6)) < 0.01)
    #expect(abs(NyxFont.uiFont(for: NyxTypography.displayMedium).lineHeight - .ui(43.2)) < 0.01)
  }

  @Test("every bundled font has its copyright notice and the SIL OFL 1.1 in a bundled licence")
  func fontLicenses() throws {
    let files = NyxFont.licenseFiles
    #expect(
      files.map(\.lastPathComponent) == [
        "OFL-BricolageGrotesque.txt", "OFL-Inter.txt", "Tabler-LICENSE.txt",
      ]
    )
    let licenses = try files.filter { $0.lastPathComponent.hasPrefix("OFL-") }
      .map { try String(contentsOf: $0, encoding: .utf8) }
    for text in licenses {
      #expect(text.contains("SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007"))
      #expect(text.contains("OTHER DEALINGS IN THE FONT SOFTWARE."))
    }
    NyxFont.registerFonts()
    for face in NyxFontFace.bundled {
      let font = CTFontCreateWithName(face.postScriptName as CFString, 17, nil)
      let license = CTFontCopyName(font, kCTFontLicenseNameKey) as String? ?? ""
      #expect(license.contains("SIL Open Font License, Version 1.1"), "\(face.fileName)")
      let notice = try #require(
        CTFontCopyName(font, kCTFontCopyrightNameKey) as String?, "\(face.fileName)"
      )
      #expect(licenses.contains { $0.hasPrefix(notice + "\n") }, "\(face.fileName): \(notice)")
    }
  }

  @Test("a colour is the same sRGB colour in UIKit and SwiftUI")
  func colorComponents() {
    let palettes = [NyxPalette.dark, .light].flatMap { palette in
      palette.colors.flatMap { name, colors in colors.map { (name, $0) } }
    }
    for (name, token) in NyxColors.all + palettes {
      let expected = [token.red, token.green, token.blue, token.alpha].map { Double($0) / 255 }

      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      #expect(token.uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha), "\(name)")
      #expect(isClose([red, green, blue, alpha].map { Double($0) }, expected), "\(name)")

      let resolved = token.color.resolve(in: EnvironmentValues())
      let components = [resolved.red, resolved.green, resolved.blue, resolved.opacity]
      #expect(isClose(components.map { Double($0) }, expected), "\(name)")
    }
  }

  @Test("the theme in the environment is the dark theme by default")
  func theme() {
    #expect(EnvironmentValues().nyxTheme == .dark)
    #expect(NyxTheme.dark.colorScheme == .dark)
    #expect(NyxTheme.light.colorScheme == .light)
  }
}

/// The dark or the light palette with its colour scheme, and the key the snapshot files them under.
struct PaletteCase: Sendable, CustomTestStringConvertible {
  let key: String
  let palette: NyxPalette
  let scheme: NyxColorScheme

  static let dark = PaletteCase(key: "dark", palette: .dark, scheme: .dark)
  static let light = PaletteCase(key: "light", palette: .light, scheme: .light)

  var testDescription: String { key }
}

/// A family and a weight, the face Compose picks for them and whether Android emboldens that face.
struct FaceCase: Sendable, CustomTestStringConvertible {
  let family: NyxFontFamily
  let weight: NyxFontWeight
  let postScriptName: String
  let syntheticBold: Bool

  init(
    _ family: NyxFontFamily,
    _ weight: NyxFontWeight,
    _ postScriptName: String,
    syntheticBold: Bool = false
  ) {
    self.family = family
    self.weight = weight
    self.postScriptName = postScriptName
    self.syntheticBold = syntheticBold
  }

  var testDescription: String { "\(family.rawValue) \(weight.value)" }
}

/// Whether every component is within a quarter of an 8-bit step of the expected one.
private func isClose(_ components: [Double], _ expected: [Double]) -> Bool {
  components.count == expected.count
    && zip(components, expected).allSatisfy { abs($0 - $1) < 0.25 / 255 }
}

/// A value of the manifest, which holds them before the UI scale, as the token holds it.
private func ui(_ value: Double) -> Double {
  Double(CGFloat.ui(CGFloat(value)))
}

/// The shape of `android-tokens.json`.
private struct AndroidTokens: Decodable {
  struct Color: Decodable {
    let name: String
    let argb: ARGB
  }

  /// One field of a palette: a flag, a colour or a list of colours.
  struct PaletteField: Decodable {
    let name: String
    let flag: Bool?
    let argb: ARGB?
    let argbs: [ARGB]?

    var values: [UInt32] { argb.map { [$0.value] } ?? argbs?.map(\.value) ?? [] }
  }

  struct Dimension: Decodable {
    let name: String
    /// The points iOS uses: Android's dp, or the iOS override or iOS-only value.
    let dp: Double
    /// Android's dp where iOS deliberately differs from it.
    let androidDp: Double?
    let iosOnly: Bool?
    /// A hairline that keeps its width under `NyxUIScale.factor`.
    let unscaled: Bool?
    let reason: String?
  }

  struct TextSize: Decodable {
    let name: String
    /// The points iOS uses.
    let sp: Double
    /// Android's sp where iOS deliberately differs from it.
    let androidSp: Double?
    let reason: String?
  }

  struct Font: Decodable {
    let file: String
    let postScriptName: String
    let weight: Int
  }

  struct FontFamily: Decodable {
    struct Face: Decodable {
      let weight: Int
      let font: String
      let postScriptName: String
    }

    let name: String
    let faces: [Face]
  }

  struct TextStyle: Decodable {
    let name: String
    let fontFamily: String
    let fontWeight: Int
    let fontSize: Double
    let lineHeight: Double
    let letterSpacing: Double
    /// Android's size and line height where iOS deliberately sets the text larger.
    let androidFontSize: Double?
    let androidLineHeight: Double?
    let reason: String?
  }

  struct ColorSchemeSlot: Decodable {
    let slot: String
    let argb: ARGB
    /// The `Color.kt` colour the slot takes, when it takes one.
    let color: String?
  }

  let colors: [Color]
  let palettes: [String: [PaletteField]]
  let dimensions: [Dimension]
  let fonts: [Font]
  let fontFamilies: [FontFamily]
  let textSizes: [TextSize]
  let textStyles: [TextStyle]
  let colorSchemes: [String: [ColorSchemeSlot]]
}

/// An ARGB colour written as `0xAARRGGBB`.
private struct ARGB: Decodable {
  let value: UInt32

  init(from decoder: any Decoder) throws {
    let text = try decoder.singleValueContainer().decode(String.self)
    guard text.hasPrefix("0x"), text.count == 10, let value = UInt32(text.dropFirst(2), radix: 16)
    else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "not 0xAARRGGBB")
      )
    }
    self.value = value
  }
}
