import CoreText
import NyxL10n
import SwiftUI
import UIKit

/// The fonts of the app: the faces bundled in `Resources/Fonts` and the font a text style draws
/// with.
///
/// A style picks its face from the faces `Type.kt` declares for its family, as Compose does, so
/// iOS draws the face Android draws. Where Android would embolden that face synthetically (a
/// weight of 600 or more, at least 200 above the face), iOS asks the family for its bold face,
/// which the bundle ships. `FontFamily.Default` is the system font.
public enum NyxFont {
  /// Registers every bundled face with this process, under its PostScript name.
  ///
  /// The registration runs once, on the first call; later calls return its result. The font
  /// functions below call it themselves.
  ///
  /// - Returns: The file names of the faces that did not register; empty when every face did.
  @discardableResult
  public static func registerFonts() -> [String] {
    registrationFailures
  }

  /// The licence files of the bundled fonts in `Resources/Licenses`, by file name: the copyright
  /// notice of each family and the SIL Open Font License 1.1, which the fonts ship under.
  static var licenseFiles: [URL] {
    (Bundle.module.urls(forResourcesWithExtension: "txt", subdirectory: "Licenses") ?? [])
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private static let registrationFailures: [String] = NyxFontFace.bundled.compactMap { face in
    register(face) ? nil : face.fileName
  }

  private static func register(_ face: NyxFontFace) -> Bool {
    guard
      let url = Bundle.module.url(
        forResource: face.fileName,
        withExtension: "ttf",
        subdirectory: "Fonts"
      )
    else {
      return false
    }
    var error: Unmanaged<CFError>?
    if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
      return true
    }
    // A face this process registered before is usable as it is.
    guard let error = error?.takeRetainedValue() else {
      return false
    }
    return CFErrorGetCode(error) == CTFontManagerError.alreadyRegistered.rawValue
  }

  /// The face `family` draws `weight` with: the face of that weight, or else the closest one by
  /// Compose's rule (below 400 lighter faces first, above 500 heavier faces first, from 400 to 500
  /// heavier faces up to 500, then lighter ones, then heavier ones). Nil for the system font.
  public static func face(for family: NyxFontFamily, weight: NyxFontWeight) -> NyxFontFace? {
    let faces = family.faces
    if let exact = faces.first(where: { $0.weight == weight }) {
      return exact
    }
    if weight < .normal {
      return closest(to: weight, in: faces, preferLighter: true)
    }
    if weight > .medium {
      return closest(to: weight, in: faces, preferLighter: false)
    }
    return closest(to: weight, in: faces.filter { $0.weight <= .medium }, preferLighter: false)
      ?? closest(to: weight, in: faces.filter { $0.weight >= .medium }, preferLighter: false)
  }

  /// Whether Android emboldens `face` synthetically to draw `weight`. Compose asks for a synthetic
  /// bold at a weight of 600 or more over a face lighter than 600, and Android 9 and later fake
  /// the bold only when the weight is also at least 200 above the face (minikin's
  /// `computeFakery`), so 600 over a 500 face draws that face as it is.
  public static func isSyntheticBold(_ weight: NyxFontWeight, over face: NyxFontFace) -> Bool {
    weight >= .semiBold && face.weight < .semiBold && weight.value - face.weight.value >= 200
  }

  /// The font of `style` at `size` points, the style's own size when nil, without Dynamic Type
  /// scaling.
  public static func uiFont(for style: NyxTextStyle, size: CGFloat? = nil) -> UIFont {
    registerFonts()
    let pointSize = size ?? style.fontSize
    guard
      let face = face(for: style.fontFamily, weight: style.fontWeight),
      let font = UIFont(name: face.postScriptName, size: pointSize)
    else {
      return .systemFont(ofSize: pointSize, weight: uiSystemWeight(style.fontWeight))
    }
    guard
      isSyntheticBold(style.fontWeight, over: face),
      let bold = font.fontDescriptor.withSymbolicTraits(.traitBold)
    else {
      return font
    }
    return UIFont(descriptor: bold, size: pointSize)
  }

  /// `size` points, or the style's own size, scaled for `category` along the Dynamic Type curve of
  /// the style's text style.
  public static func scaledSize(
    for style: NyxTextStyle,
    size: CGFloat? = nil,
    category: UIContentSizeCategory
  ) -> CGFloat {
    // UIFontMetrics rounds a scaled value to a device pixel; scaling a large reference value keeps
    // the factor exact.
    let reference: CGFloat = 1000
    let factor =
      UIFontMetrics(forTextStyle: style.uiTextStyle).scaledValue(
        for: reference, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
      / reference
    return (size ?? style.fontSize) * factor
  }

  /// The UIKit font of `style` at the system's current text size, for views that do not go
  /// through `View.nyxTextStyle(_:)`.
  public static func scaledUIFont(for style: NyxTextStyle) -> UIFont {
    UIFontMetrics(forTextStyle: style.uiTextStyle).scaledFont(for: uiFont(for: style))
  }

  /// The SwiftUI font of `style` at `size` points, the style's own size when nil, without Dynamic
  /// Type scaling. `View.nyxTextStyle(_:)` applies a style with Dynamic Type.
  ///
  /// Use `scalingFont(for:)` for a font that follows the text size by itself.
  public static func font(for style: NyxTextStyle, size: CGFloat? = nil) -> Font {
    registerFonts()
    let pointSize = size ?? style.fontSize
    guard let face = face(for: style.fontFamily, weight: style.fontWeight) else {
      return .system(size: pointSize, weight: systemWeight(style.fontWeight))
    }
    let font = Font.custom(face.postScriptName, fixedSize: pointSize)
    return isSyntheticBold(style.fontWeight, over: face) ? font.bold() : font
  }

  /// The SwiftUI font of `style` that follows the text size by itself, along the curve of the
  /// style's `dynamicTypeStyle`. The system font does not scale on its own and stays at its size.
  public static func scalingFont(for style: NyxTextStyle) -> Font {
    registerFonts()
    guard let face = face(for: style.fontFamily, weight: style.fontWeight) else {
      return .system(size: style.fontSize, weight: systemWeight(style.fontWeight))
    }
    let font = Font.custom(
      face.postScriptName, size: style.fontSize, relativeTo: style.dynamicTypeStyle)
    return isSyntheticBold(style.fontWeight, over: face) ? font.bold() : font
  }

  private static func closest(
    to weight: NyxFontWeight,
    in faces: [NyxFontFace],
    preferLighter: Bool
  ) -> NyxFontFace? {
    let heavier = faces.filter { $0.weight > weight }.min { $0.weight < $1.weight }
    let lighter = faces.filter { $0.weight < weight }.max { $0.weight < $1.weight }
    return preferLighter ? lighter ?? heavier : heavier ?? lighter
  }

  /// The system weight nearest to `weight`, 100 per step from ultra light to black.
  private static func systemWeight(_ weight: NyxFontWeight) -> Font.Weight {
    let weights: [Font.Weight] = [
      .ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black,
    ]
    return weights[step(weight)]
  }

  private static func uiSystemWeight(_ weight: NyxFontWeight) -> UIFont.Weight {
    let weights: [UIFont.Weight] = [
      .ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black,
    ]
    return weights[step(weight)]
  }

  /// The index of `weight` on the 100 to 900 scale, rounded to the nearest 100.
  private static func step(_ weight: NyxFontWeight) -> Int {
    min(max((weight.value + 50) / 100, 1), 9) - 1
  }
}

extension View {
  /// Draws the text in this view in `style`: its font, letter spacing and line height, scaled with
  /// Dynamic Type along the curve of the style's `dynamicTypeStyle`, as Android scales sp with the
  /// font size setting.
  ///
  /// The line height is the font's own line height plus line spacing, so it applies between the
  /// lines of a paragraph. Line spacing only adds space: a style whose line height is below the
  /// font's own (`displayLarge` and `displayMedium`, over Bricolage Grotesque's 1.2 em line) draws
  /// the font's line height.
  public func nyxTextStyle(_ style: NyxTextStyle) -> some View {
    modifier(NyxTextStyleModifier(style: style))
  }
}

extension View {
  /// Draws the text in the system monospaced font at `size` points, scaled with Dynamic Type along
  /// the curve of `style`.
  public func nyxMonospacedFont(size: CGFloat, relativeTo style: Font.TextStyle) -> some View {
    modifier(NyxMonospacedModifier(size: size, style: style))
  }
}

private struct NyxMonospacedModifier: ViewModifier {
  @NyxScale private var scale: CGFloat
  private let size: CGFloat

  init(size: CGFloat, style: Font.TextStyle) {
    self.size = size
    _scale = NyxScale(relativeTo: style)
  }

  func body(content: Content) -> some View {
    content.font(.system(size: size * scale, design: .monospaced))
  }
}

private struct NyxTextStyleModifier: ViewModifier {
  let style: NyxTextStyle

  /// One point, scaled with Dynamic Type along the style's curve.
  @NyxScale private var point: CGFloat

  init(style: NyxTextStyle) {
    self.style = style
    _point = NyxScale(relativeTo: style.dynamicTypeStyle)
  }

  func body(content: Content) -> some View {
    let size = style.fontSize * point
    let fontLineHeight = NyxFont.uiFont(for: style, size: size).lineHeight
    let spacing = L10n.language.isTracked ? style.letterSpacing : max(0, style.letterSpacing)
    content
      .font(NyxFont.font(for: style, size: size))
      .tracking(spacing * point)
      .lineSpacing(max(0, style.lineHeight * point - fontLineHeight))
  }
}
