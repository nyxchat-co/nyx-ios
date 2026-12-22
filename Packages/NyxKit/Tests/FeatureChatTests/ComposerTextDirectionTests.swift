import Testing
import UIKit

@testable import FeatureChat

/// The app forces the layout direction of its language on every view (`AppLayoutDirection`), the
/// composer's text view included, so the composer sets the direction of the text from the text.
@MainActor
struct ComposerTextDirectionTests {
  @Test(
    "the composer runs a text in the direction of its first letter",
    arguments: [
      ("مرحبا", NSWritingDirection.rightToLeft), ("שלום", .rightToLeft),
      ("123 مرحبا", .rightToLeft), ("Hello مرحبا", .leftToRight), ("Zdravo", .leftToRight),
      ("", .natural), ("123 !", .natural),
    ])
  func directionOfTheFirstLetter(text: String, direction: NSWritingDirection) {
    #expect(ComposerTextView.writingDirection(of: text) == direction)
  }

  @Test(
    "the composer of an app forced left to right aligns each text by its own direction",
    arguments: [("مرحبا بالعالم", true), ("Hello world", false)])
  func alignsByContent(text: String, alignsRight: Bool) {
    let view = PasteAwareTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 100))
    view.semanticContentAttribute = .forceLeftToRight
    view.textContainer.lineFragmentPadding = 0
    view.attributedText = NSAttributedString(
      string: text,
      attributes: [
        .font: UIFont.systemFont(ofSize: 17),
        .paragraphStyle: ComposerTextView.paragraph(of: text, lineSpacing: 0),
      ])

    let layout = view.layoutManager
    layout.ensureLayout(for: view.textContainer)
    let drawn = layout.usedRect(for: view.textContainer)
    #expect(drawn.width > 0 && drawn.width < 240)
    #expect((drawn.midX > 160) == alignsRight, "\(text) drawn at \(drawn)")
  }
}
