import SwiftUI
import Testing
import UIKit

@testable import NyxDesignSystem

@Suite
struct DynamicTypeScaleTests {
  @Test(
    "every style keeps its size at the default text size and grows at an accessibility size",
    arguments: NyxTypography.all.map(\.android))
  func scalesFromTheDefaultSize(name: String) throws {
    let style = try #require(NyxTypography.all.first { $0.android == name }?.style)

    let atDefault = NyxFont.scaledSize(for: style, category: .large)
    let atAccessibility = NyxFont.scaledSize(
      for: style, category: .accessibilityExtraExtraExtraLarge)

    #expect(abs(atDefault - style.fontSize) < 0.001)
    #expect(atAccessibility > style.fontSize)
  }

  @Test("each style follows the system text style its role maps to")
  func mapsStylesToTextStyles() {
    let expected: [String: Font.TextStyle] = [
      "displayLarge": .largeTitle, "displayMedium": .largeTitle, "headlineLarge": .title,
      "headlineMedium": .title2, "titleLarge": .title3, "titleMedium": .headline,
      "bodyLarge": .body, "bodyMedium": .subheadline, "bodySmall": .footnote,
      "titleSmall": .body, "labelLarge": .body, "ChatMessageBody": .body,
      "ButtonLabelLarge": .title2, "ButtonLabelMedium": .title3, "ButtonLabelSmall": .headline,
    ]
    for (name, style) in NyxTypography.all {
      #expect(style.dynamicTypeStyle == expected[name], "\(name)")
    }
  }

  @Test("a merged style keeps its text style")
  func mergingKeepsTheTextStyle() {
    let merged = NyxTypography.bodySmall.merging(fontWeight: .semiBold, fontSize: 13)

    #expect(merged.dynamicTypeStyle == .footnote)
  }

  @Test("the factor of a point is not snapped to a device pixel")
  func factorIsExact() {
    let style = NyxTypography.bodyLarge
    let metrics = UIFontMetrics(forTextStyle: style.uiTextStyle)

    for category in [UIContentSizeCategory.extraSmall, .accessibilityExtraExtraExtraLarge] {
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let exact = metrics.scaledValue(for: 100_000, compatibleWith: traits) / 100_000

      #expect(abs(NyxFont.scaledSize(for: style, size: 1, category: category) - exact) < 0.001)
    }
  }
}
