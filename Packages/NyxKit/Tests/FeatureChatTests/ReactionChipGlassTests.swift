import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

@MainActor
@Suite
struct ReactionChipGlassTests {
  @Test(arguments: [
    (fill: AnyShapeStyle(Color.red) as AnyShapeStyle?, topRedder: true),
    (fill: nil, topRedder: false),
  ])
  func bubbleFillShowsOnTheHalfOnTheBubble(fill: AnyShapeStyle?, topRedder: Bool) {
    let strip = ReactionStripUi(chips: [ReactionChipUi(emoji: "👍", count: 1, own: false)])
    let snapshot = ViewSnapshot(
      ReactionStrip(strip: strip, bubbleFill: fill, onToggle: { _ in }),
      size: CGSize(width: 60, height: 24))

    let top = Int(snapshot.rgb(x: 5, y: 6) >> 16 & 0xFF)
    let bottom = Int(snapshot.rgb(x: 5, y: 18) >> 16 & 0xFF)
    if topRedder {
      #expect(top - bottom >= 40)
    } else {
      // The glass's own rim is a little lighter at the top; a bubble's red is far stronger
      #expect(abs(top - bottom) < 40)
    }
  }
}
