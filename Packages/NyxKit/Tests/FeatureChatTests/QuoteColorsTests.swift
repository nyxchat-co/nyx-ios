import NyxDesignSystem
import NyxProtocol
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The colours of a quote, in a bubble and above the composer: tints of the text colour of the
/// surface they stand on, never the theme's accent.
@MainActor
struct QuoteColorsTests {
  private static let scheme = NyxTheme.dark.colorScheme

  /// The surfaces a quote stands on and the text colour of each: our accent bubble, an incoming
  /// glass bubble and the composer's glass.
  private static let surfaces: [(name: String, content: NyxColor)] = [
    ("outgoing bubble", scheme.onPrimary), ("incoming bubble", scheme.onSurface),
    ("reply bar", scheme.onSurface),
  ]

  private static func isNeutral(_ color: NyxColor) -> Bool {
    let red = (color.argb >> 16) & 0xFF
    let green = (color.argb >> 8) & 0xFF
    let blue = color.argb & 0xFF
    // The dark theme's ink is #090C10, a near black with a faint blue cast, and counts as neutral;
    // the accent, which a quote must never take, is far apart in its channels
    return max(red, green, blue) - min(red, green, blue) <= 8
  }

  @Test("the bar and the author's name are the surface's text colour, neutral and not accent")
  func neutralOnEverySurface() {
    for surface in Self.surfaces {
      let bar = QuoteBlockDefaults.barColor(on: surface.content)
      let author = QuoteBlockDefaults.authorColor(on: surface.content)

      #expect(Self.isNeutral(bar), "\(surface.name) bar")
      #expect(Self.isNeutral(author), "\(surface.name) author")
      #expect(bar != Self.scheme.primary, "\(surface.name) bar")
      #expect(author != Self.scheme.primary, "\(surface.name) author")
    }
  }

  @Test("the bar and the author's name are the text colour itself, opaque")
  func barAndAuthorRecipe() {
    for surface in Self.surfaces {
      #expect(QuoteBlockDefaults.barColor(on: surface.content) == surface.content)
      #expect(QuoteBlockDefaults.authorColor(on: surface.content) == surface.content)
      #expect((QuoteBlockDefaults.barColor(on: surface.content).argb >> 24) == 0xFF)
    }
  }

  @Test("the theme's primary, which the reply bar drew its bar and name in, is a blue")
  func primaryIsBlue() {
    // What the old bar looked like: blue above red and green, so not a colour a quote may take
    let primary = Self.scheme.primary.argb
    #expect(!Self.isNeutral(Self.scheme.primary))
    #expect((primary & 0xFF) > ((primary >> 16) & 0xFF))
  }

  @Test("the quote's bar on the accent bubble is the bubble's text colour, not an accent blend")
  func quoteBarOnAccentBubbleIsOpaque() {
    let quote = QuoteUi(
      targetId: "m1", senderId: "did:key:zAna", isOwn: false, kind: .text, text: "See you at six",
      available: true)
    let snapshot = ViewSnapshot(
      QuoteBlock(quote: quote, author: "Ana", onBubble: Self.scheme.onPrimary, onClick: {})
        .nyxTheme(),
      size: CGSize(width: 240, height: 60),
      background: Self.scheme.primary.color)
    let white = Self.scheme.onPrimary.argb & 0xFFFFFF
    let violet = Self.scheme.primary.argb & 0xFFFFFF
    // The three points at the block's start edge, over the lines of the quote
    let bar = CGRect(x: 0, y: 8, width: 3, height: 12)

    #expect(snapshot.isDrawn)
    // The bar is the text colour in every pixel of it, where a faded one is a blend with the accent
    #expect(snapshot.count(near: white, tolerance: 6, in: bar) == 36)
    #expect(snapshot.count(near: violet, tolerance: 40, in: bar) == 0)
  }

  @Test("the reply bar paints no accent pixel, and paints its bar and name")
  func replyBarPaintsNoAccent() {
    let snapshot = ViewSnapshot(
      ReplyBar(
        replyTo: ReplyTo(id: "m1", senderId: "did:key:zAna", kind: .text, text: "See you at six"),
        author: "Ana", onCancel: {}
      )
      .nyxTheme(),
      size: CGSize(width: 375, height: 72))
    let violet = Self.scheme.primary.argb & 0xFFFFFF

    #expect(snapshot.isDrawn)
    // The bar and the lines of text are there ...
    #expect(snapshot.countNot(near: 0x000000) > 200)
    // ... and none of them is the theme's accent, nor a tint of it a pixel away
    #expect(snapshot.count(near: violet, tolerance: 40) == 0)
  }
}
