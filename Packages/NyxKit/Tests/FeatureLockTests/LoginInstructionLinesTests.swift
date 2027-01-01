import SwiftUI
import Testing
import UIKit

@testable import FeatureLock
@testable import NyxDesignSystem
@testable import NyxL10n

/// nyx-android's `LogInInstructionLinesUiTest`, over both of iOS's wordings, measured with Core
/// Text on the two narrowest iPhone widths.
@MainActor
@Suite
struct LoginInstructionLinesTests {
  @Test(
    "no line of the Serbian instruction is a single word", arguments: [320, 390] as [CGFloat],
    [UIContentSizeCategory.large, .extraExtraLarge])
  func serbianLines(screenWidth: CGFloat, category: UIContentSizeCategory) throws {
    let style = LoginContent.fingerprintInstructionStyle
    let point = NyxFont.scaledSize(for: style, category: category) / style.fontSize
    let column = screenWidth - 2 * LoginContent.padding
    let named = try #require(
      Localizer.shared.format(
        L10nKey.loginTouchBiometricInstructionDevice.rawValue, in: .serbian))
    let generic = try #require(
      Localizer.shared.format(L10nKey.loginTouchFingerprintInstruction.rawValue, in: .serbian))

    for text in [generic, String(format: named, "Face ID")] {
      let balanced = BalancedLines(text, style: style, point: point)
      let lines = balanced.lines(at: balanced.width(within: column))

      #expect(lines.count == balanced.lines(at: column).count)
      #expect(lines.count > 1)
      #expect(lines.allSatisfy { $0.contains(" ") }, "\(lines)")
      #expect(lines.joined(separator: " ") == text)
    }
  }
}
