import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The text of one's own bubble is the palette's content colour: the bubble is the accent at a
/// fraction of its alpha over the background, so white on it reads only in the dark palette. The
/// scheme's `onPrimary`, which is white in both, would leave the light bubble at about 1.4:1. The
/// contrast on each accent stop is held by `NyxPaletteTests`. The port of nyx-android's
/// `OwnMessageColoursTest`.
@MainActor
struct OwnMessageColoursTests {
  @Test(
    "the body and the time are drawn in Ink on the light bubble and in white on the dark one",
    arguments: [(ThemeMode.light, UInt32(0x090C10)), (.dark, 0xFFFFFF)])
  func textColour(mode: ThemeMode, content: UInt32) {
    let page = NyxTheme.resolved(for: mode, systemDark: false).colors.background
    let snapshot = ViewSnapshot(
      OwnMessageRow(content: "see you at nine", time: "10:00", status: .sent, startsRun: true)
        .frame(width: 300, alignment: .trailing)
        .nyxTheme(mode),
      size: CGSize(width: 300, height: 80), background: page.color)

    #expect(snapshot.isDrawn)
    #expect(snapshot.count(near: content) > 30)
  }
}

@MainActor
struct BigEmojiRowTests {
  private func light(_ status: MessageStatus) -> Int {
    let page = NyxTheme.resolved(for: .dark, systemDark: false).colors.background
    let snapshot = ViewSnapshot(
      OwnMessageRow(content: "\u{1F44D}", time: "10:00", status: status, startsRun: true)
        .frame(width: 300, alignment: .trailing)
        .nyxTheme(.dark),
      size: CGSize(width: 300, height: 120), background: page.color)
    var total = 0
    for y in 0..<snapshot.height {
      for x in 0..<snapshot.width {
        let pixel = snapshot.rgb(x: x, y: y)
        total += Int(pixel >> 16 & 0xFF) + Int(pixel >> 8 & 0xFF) + Int(pixel & 0xFF)
      }
    }
    return total
  }

  @Test("a bare emoji that is still sending is dimmed, as a bubble is")
  func sendingIsDimmed() {
    #expect(light(.sending) < light(.sent))
  }
}

struct OtherBubbleFillTests {
  @Test("their bubble fill is opaque in both palettes", arguments: [ThemeMode.light, .dark])
  func isOpaque(mode: ThemeMode) {
    let colors = NyxTheme.resolved(for: mode, systemDark: false).colors
    let fill = MessageItemDefaults.otherBubbleFill(
      onSurface: colors.content, over: colors.background)

    #expect(fill.alpha == 255)
  }
}
