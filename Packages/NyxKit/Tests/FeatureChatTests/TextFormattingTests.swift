import Foundation
import NyxDesignSystem
import Testing

@testable import FeatureChat

/// `TextFormatting`, over the vectors shared with nyx-android.
///
/// PROVENANCE: `Resources/text_formatting_vectors.json` is a byte copy of nyx-android
/// `app/src/test/resources/text_formatting_vectors.json` at commit
/// 56b82332be9e286c451956acc635caa3b235cb11 (branch `feat/mentions`),
/// sha256 5cd92d58fdb23270fc431e1c49bca1bac629ad5344ba18cc8ef28d14341ba8fd.
struct TextFormattingTests {
  struct Vector: Decodable, Sendable {
    struct Span: Decodable, Sendable {
      let style: String
      let start: Int
      let end: Int
    }
    let name: String
    let input: String
    let links: [[Int]]?
    let opaque: [[Int]]?
    let text: String
    let spans: [Span]
  }

  static let vectors: [Vector] = {
    let url = Bundle.module.url(forResource: "text_formatting_vectors", withExtension: "json")!
    return try! JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
  }()

  @Test("the shared vectors", arguments: vectors)
  func sharedVectors(_ vector: Vector) {
    let formatted = TextFormatting.parse(
      vector.input, skip: (vector.links ?? []).map { $0[0]..<$0[1] },
      opaque: (vector.opaque ?? []).map { $0[0]..<$0[1] })

    #expect(formatted.text == vector.text, "\(vector.name)")
    #expect(
      formatted.spans.map { "\($0.style.rawValue) \($0.start)..<\($0.end)" }
        == vector.spans.map { "\($0.style) \($0.start)..<\($0.end)" },
      "\(vector.name)")
  }

  @Test("a link inside a styled run and a search mark land on the shown text")
  func linkAndMarkOnShownText() {
    let text = "*see https://example.org/x_y now*"
    let links = LinkDetector.links(text)

    let marked = MessageBodyText.marked(
      text, ranges: ChatSearch.matchRanges(text, query: "now"), isCurrent: false, markFont: .body,
      color: NyxPalette.dark.content, links: links)

    #expect(String(marked.characters) == "see https://example.org/x_y now")
    let linked = marked.runs.first { $0.link != nil }
    #expect(linked.map { String(marked[$0.range].characters) } == "https://example.org/x_y")
    let background = marked.runs.filter { $0.backgroundColor != nil }
    #expect(background.map { String(marked[$0.range].characters) } == ["now"])
    #expect(marked.runs.allSatisfy { $0.inlinePresentationIntent == .stronglyEmphasized })
  }

  @Test("a nested style keeps the one around it")
  func nestedStylesAdd() {
    let marked = MessageBodyText.marked(
      "*bold _both_ `all`*", ranges: [], isCurrent: false, markFont: .body,
      color: NyxPalette.dark.content)

    let intents = marked.runs.map {
      (String(marked[$0.range].characters), $0.inlinePresentationIntent)
    }
    #expect(intents.map(\.0) == ["bold ", "both", " ", "all"])
    #expect(
      intents.map(\.1) == [
        .stronglyEmphasized, [.stronglyEmphasized, .emphasized], .stronglyEmphasized,
        [.stronglyEmphasized, .code],
      ])
  }

  @Test("unclosed openers cost linear time")
  func unclosedOpenersAreLinear() {
    let started = ContinuousClock.now
    let many = String(repeating: "*a ", count: 30_000)
    let block = "```" + String(repeating: "`a ", count: 30_000)

    #expect(TextFormatting.parse(many).spans.isEmpty)
    #expect(TextFormatting.parse(block).spans.isEmpty)
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test("a marker next to a link is not taken, and the JVM's character classes decide")
  func edges() {
    #expect(TextFormatting.parse("*x a.com*/b.com", skip: [3..<8, 9..<14]).spans.isEmpty)
    #expect(TextFormatting.parse("e\u{0301}*a*").spans.count == 1)
    #expect(TextFormatting.parse("*\u{0085}a*").spans.count == 1)
    #expect(TextFormatting.parse("*\u{001C}a*").spans.isEmpty)
  }
}
