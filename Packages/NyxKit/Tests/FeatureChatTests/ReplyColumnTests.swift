import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// A reply bubble is as wide as its widest part, the quote's own width included, and the quote
/// runs the whole width.
@MainActor
struct ReplyColumnTests {
  struct Case: CustomTestStringConvertible, Sendable {
    let name: String
    let alignment: HorizontalAlignment
    let otherWidth: CGFloat
    let quoteWidth: CGFloat
    let rowWidth: CGFloat
    let column: CGFloat
    var testDescription: String { name }
  }

  nonisolated static let cases = [
    Case(
      name: "short reply to a long message", alignment: .leading, otherWidth: 60, quoteWidth: 180,
      rowWidth: 300, column: 180),
    Case(
      name: "long reply to a short message", alignment: .leading, otherWidth: 220, quoteWidth: 90,
      rowWidth: 300, column: 220),
    Case(
      name: "quote wider than the row", alignment: .trailing, otherWidth: 60, quoteWidth: 500,
      rowWidth: 300, column: 300),
    Case(
      name: "own bubble", alignment: .trailing, otherWidth: 120, quoteWidth: 200, rowWidth: 300,
      column: 200),
  ]

  @Test(
    "the column takes the larger of its content and the quote, and the quote fills it",
    arguments: cases)
  func widths(_ test: Case) {
    let recorder = FrameRecorder()
    let content = ReplyColumn(alignment: test.alignment) {
      Color.blue.frame(idealWidth: test.quoteWidth, maxWidth: .infinity)
        .frame(height: 20)
        .reportsFrame("quote", to: recorder)
        .replyQuote()
      VStack(alignment: test.alignment, spacing: 0) {
        Color.red.frame(width: test.otherWidth, height: 10)
          .reportsFrame("other", to: recorder)
        Spacer().frame(height: 4)
      }
    }
    .frame(maxWidth: test.rowWidth, alignment: .topLeading)

    LayoutHost.layOut(content, size: CGSize(width: test.rowWidth, height: 100))

    #expect(recorder.frames["quote"]?.minX == 0)
    #expect(recorder.frames["quote"]?.width == test.column)
    let other = recorder.frames["other"]
    #expect(other?.width == test.otherWidth)
    #expect(other?.minX == (test.alignment == .leading ? 0 : test.column - test.otherWidth))
  }

  private static let paragraph = String(
    repeating: "A caption long enough to wrap onto several lines of the bubble. ", count: 4)

  private static func card() -> some View {
    LinkPreviewCard(
      preview: LinkPreviewUi(
        url: "https://example.org/a", title: "A page with a long title that wraps",
        pageDescription: "What the page says about itself, long enough for two or three lines.",
        host: "example.org", hasThumb: false),
      messageId: "m1", onBubble: NyxTheme.dark.colorScheme.onSurface, onClick: {})
  }

  @Test(
    "a card keeps its full height under the text, and the text under a photo",
    arguments: [true, false])
  func partsKeepTheirHeight(aboveCard: Bool) throws {
    let recorder = FrameRecorder()
    let text = Text(Self.paragraph + Self.paragraph).frame(maxWidth: .infinity, alignment: .leading)
    let card = Self.card()
    let content = ReplyColumn(alignment: .leading) {
      Color.blue.frame(idealWidth: 60, maxWidth: .infinity).frame(height: 20).replyQuote()
      VStack(alignment: .leading, spacing: 0) {
        if aboveCard {
          text
          card.reportsFrame("part", to: recorder)
        } else {
          Color.gray.aspectRatio(16 / 9, contentMode: .fit)
          text.reportsFrame("part", to: recorder)
        }
      }
    }
    .frame(maxWidth: 300, alignment: .topLeading)
    .nyxTheme()

    LayoutHost.layOut(content, size: CGSize(width: 300, height: 900))

    let placed = try #require(recorder.frames["part"])
    let alone = aboveCard ? AnyView(card) : AnyView(text)
    let natural = LayoutHost.fittingSize(
      of: alone.frame(width: placed.width).nyxTheme(),
      proposal: CGSize(width: placed.width, height: .infinity))
    // The hosting controller rounds its size up to a pixel
    #expect(abs(placed.height - natural.height) <= 0.5)
  }
}
