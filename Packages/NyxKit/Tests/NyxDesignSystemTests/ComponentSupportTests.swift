import SwiftUI
import Testing
import UIKit

@testable import NyxDesignSystem

/// `NyxColor.copy(alpha:)` against the bytes Compose's `Color.copy(alpha =)` packs, worked out
/// by hand as `alpha × 255 + 0.5` truncated.
struct ColorCopyTests {
  static let alphaBytes: [(Float, UInt32)] = [
    (0.05, 0x0D), (0.08, 0x14), (0.1, 0x1A), (0.12, 0x1F), (0.15, 0x26), (0.18, 0x2E),
    (0.25, 0x40), (0.3, 0x4D), (0.38, 0x61), (0.5, 0x80), (0.6, 0x99), (0.7, 0xB3),
    (0.75, 0xBF), (1, 0xFF), (0, 0x00),
  ]

  @Test("the alpha byte is alpha × 255 + 0.5, truncated", arguments: alphaBytes)
  func alphaByte(alpha: Float, byte: UInt32) {
    #expect(NyxPalette.dark.content.copy(alpha: alpha).argb == byte << 24 | 0x00FF_FFFF)
  }

  @Test("the colour channels stay, and an alpha out of 0...1 clamps")
  func channelsAndClamping() {
    #expect(NyxColor(argb: 0xFF80_AAFF).copy(alpha: 0.25).argb == 0x4080_AAFF)
    #expect(NyxPalette.dark.content.copy(alpha: 1.5).argb == 0xFFFF_FFFF)
    #expect(NyxPalette.dark.content.copy(alpha: -1).argb == 0x00FF_FFFF)
  }

  @Test("the ripple's pressed opacity and timings are Material 3's")
  func motion() {
    #expect(ComposeMotion.pressedAlpha == 0.1)
    #expect(ComposeMotion.longPressDuration == 0.4)
  }
}

/// The text styles of the components: which ones draw a line taller than Android's, because
/// iOS cannot draw a line tighter than the font's own (`docs/parity.md`).
struct ComponentTextStyleTests {
  @Test("only the PIN key and dot, the badge, Recent and two group texts ask for a tighter line")
  func tightLines() {
    let tight = ComponentTextStyles.all.filter { entry in
      let fontLine = NyxFont.uiFont(for: entry.style).lineHeight
      return entry.style.lineHeight > 0 && entry.style.lineHeight < fontLine - 0.5
    }
    #expect(
      Set(tight.map(\.name)) == [
        "pinKey", "pinDot", "badge", "recentContactsTitle", "createGroupInitials",
        "createGroupTitle",
      ])
  }

  @Test("a generated avatar's initials are 0.4 of its size")
  func avatarInitials() {
    #expect(abs(ComponentTextStyles.avatarInitials(size: 48).fontSize - 19.2) < 0.0001)
    #expect(abs(ComponentTextStyles.avatarInitials(size: 36).fontSize - 14.4) < 0.0001)
  }

  @Test("a Text inside a button keeps labelLarge's line and spacing, outside bodyLarge's")
  func ambientStyles() {
    #expect(ComponentTextStyles.buttonAmbient.fontFamily == .systemDefault)
    #expect(ComponentTextStyles.buttonAmbient.lineHeight == .ui(22))
    #expect(ComponentTextStyles.buttonAmbient.letterSpacing == .ui(-0.408))
    #expect(ComponentTextStyles.rowName.fontFamily == .bricolageGrotesque)
    #expect(ComponentTextStyles.rowName.lineHeight == .ui(24))
    #expect(ComponentTextStyles.rowName.letterSpacing == .ui(-0.8))
  }
}

/// `BidiIsolate`: the name another person chose, kept from reordering the sentence around it.
struct BidiIsolateTests {
  @Test("a name goes between a first-strong isolate and its end")
  func wrapsTheName() {
    #expect(BidiIsolate.wrap("Mark") == "\u{2068}Mark\u{2069}")
    #expect(BidiIsolate.wrap("") == "\u{2068}\u{2069}")
  }
}
