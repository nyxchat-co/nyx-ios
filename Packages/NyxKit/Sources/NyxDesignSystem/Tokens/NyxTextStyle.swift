import CoreGraphics
import SwiftUI
import UIKit

/// A text style, as Compose's `TextStyle` sets it in `Type.kt`: family, weight, size, line height
/// and letter spacing. Sizes are points, one point per sp.
///
/// `NyxTypography` holds the app's styles. A screen that needs a variant changes a copy, as Android
/// calls `copy(fontWeight = ...)`.
public struct NyxTextStyle: Hashable, Sendable {
  public var fontFamily: NyxFontFamily
  public var fontWeight: NyxFontWeight
  public var fontSize: CGFloat
  /// The height of one line of text, from baseline to baseline.
  public var lineHeight: CGFloat
  /// The space added between characters, in points.
  public var letterSpacing: CGFloat
  /// The system text style whose Dynamic Type curve this style's size follows.
  public var dynamicTypeStyle: Font.TextStyle

  public init(
    fontFamily: NyxFontFamily,
    fontWeight: NyxFontWeight,
    fontSize: CGFloat,
    lineHeight: CGFloat,
    letterSpacing: CGFloat,
    dynamicTypeStyle: Font.TextStyle = .body
  ) {
    self.fontFamily = fontFamily
    self.fontWeight = fontWeight
    self.fontSize = fontSize
    self.lineHeight = lineHeight
    self.letterSpacing = letterSpacing
    self.dynamicTypeStyle = dynamicTypeStyle
  }

  /// `dynamicTypeStyle` as UIKit names it.
  public var uiTextStyle: UIFont.TextStyle {
    switch dynamicTypeStyle {
    case .largeTitle: .largeTitle
    case .title: .title1
    case .title2: .title2
    case .title3: .title3
    case .headline: .headline
    case .subheadline: .subheadline
    case .callout: .callout
    case .footnote: .footnote
    case .caption: .caption1
    case .caption2: .caption2
    default: .body
    }
  }
}

/// A font weight on the 1 to 1000 scale of Compose's `FontWeight` and of OpenType, with Compose's
/// named weights.
public struct NyxFontWeight: Hashable, Comparable, Sendable {
  /// The weight, 400 for normal and 700 for bold.
  public let value: Int

  public init(_ value: Int) {
    precondition((1...1000).contains(value), "a font weight is between 1 and 1000")
    self.value = value
  }

  public static let thin = NyxFontWeight(100)
  public static let extraLight = NyxFontWeight(200)
  public static let light = NyxFontWeight(300)
  public static let normal = NyxFontWeight(400)
  public static let medium = NyxFontWeight(500)
  public static let semiBold = NyxFontWeight(600)
  public static let bold = NyxFontWeight(700)
  public static let extraBold = NyxFontWeight(800)
  public static let black = NyxFontWeight(900)

  public static func < (lhs: NyxFontWeight, rhs: NyxFontWeight) -> Bool {
    lhs.value < rhs.value
  }
}

/// One face of a font family: a font file in `Resources/Fonts` and the weight it draws.
public struct NyxFontFace: Hashable, Sendable {
  public let weight: NyxFontWeight
  /// The file name in `Resources/Fonts`, without the `.ttf` extension; the Android resource name.
  public let fileName: String
  /// The PostScript name the face registers under, which `UIFont(name:size:)` looks it up by.
  public let postScriptName: String
}
