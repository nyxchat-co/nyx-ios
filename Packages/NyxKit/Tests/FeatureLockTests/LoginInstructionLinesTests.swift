import SwiftUI
import Testing
import UIKit
import ViewInspector

@testable import FeatureLock
@testable import NyxDesignSystem
@testable import NyxL10n

/// nyx-android's `LogInInstructionLinesUiTest`, over both of iOS's wordings, measured with Core
/// Text on iPhone widths.
@MainActor
@Suite
struct LoginInstructionLinesTests {
  /// The two wordings in `language` as the screen passes them on, for a device with Face ID.
  private func wordings(in language: AppLanguage) throws -> [String] {
    let named = try #require(
      Localizer.shared.format(
        L10nKey.loginTouchBiometricInstructionDevice.rawValue, in: language))
    let generic = try #require(
      Localizer.shared.format(L10nKey.loginTouchFingerprintInstruction.rawValue, in: language))
    return [generic, String(format: named, "Face ID")].map(
      LoginContent.keepingBiometryNamesWhole)
  }

  private func balancedLines(
    _ text: String, screenWidth: CGFloat, category: UIContentSizeCategory
  ) -> (lines: [String], unbalancedCount: Int) {
    let style = LoginContent.fingerprintInstructionStyle
    let point = NyxFont.scaledSize(for: style, category: category) / style.fontSize
    let column = screenWidth - 2 * LoginContent.padding
    let balanced = BalancedLines(text, style: style, point: point)
    return (balanced.lines(at: balanced.width(within: column)), balanced.lines(at: column).count)
  }

  @Test(
    "no line of the Serbian instruction is a single word",
    arguments: [320, 375, 390] as [CGFloat],
    [UIContentSizeCategory.large, .extraExtraLarge])
  func serbianLines(screenWidth: CGFloat, category: UIContentSizeCategory) throws {
    for text in try wordings(in: .serbian) {
      let (lines, count) = balancedLines(text, screenWidth: screenWidth, category: category)

      #expect(lines.count == count)
      #expect(lines.count > 1)
      #expect(lines.allSatisfy { $0.contains(" ") }, "\(lines)")
      #expect(lines.joined(separator: " ") == text)
    }
  }

  @Test(
    "the biometry's name stays on one line in Japanese and Korean",
    arguments: [320, 375, 390, 393] as [CGFloat],
    [UIContentSizeCategory.large, .extraExtraLarge])
  func nameKeptWhole(screenWidth: CGFloat, category: UIContentSizeCategory) throws {
    for text in try wordings(in: .japanese) + wordings(in: .korean) {
      let (lines, _) = balancedLines(text, screenWidth: screenWidth, category: category)

      let names = ["Face\u{00A0}ID", "Touch\u{00A0}ID"].filter(text.contains)
      #expect(!names.isEmpty)
      for name in names {
        #expect(lines.contains { $0.contains(name) }, "\(lines)")
      }
    }
  }

  @Test("a text with a line break keeps the width it is offered when that has no end")
  func endlessWidth() {
    let balanced = BalancedLines(
      "one two\nthree", style: LoginContent.fingerprintInstructionStyle, point: 1)

    #expect(balanced.width(within: .infinity) == .infinity)
  }

  @Test("the lock screen draws the instruction in balanced lines, the biometry's name kept whole")
  func lockScreenUsesBalancedText() throws {
    let screen = LoginFingerprint(onSwitchToPin: {}, onFingerprintClicked: {})

    let instruction = try screen.inspect().find(BalancedText.self).actualView()

    #expect(
      instruction.text
        == LoginContent.keepingBiometryNamesWhole(
          DeviceBiometry.currentText(
            named: .loginTouchBiometricInstructionDevice,
            generic: .loginTouchFingerprintInstruction)))
    #expect(instruction.text.contains("\u{00A0}ID"))
  }
}
