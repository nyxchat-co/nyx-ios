import NyxL10n
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureSettings

struct LicenceBlocksTests {
  struct ParseCase: CustomTestStringConvertible, Sendable {
    let name: String
    let text: String
    let blocks: [LicenceBlock]
    var testDescription: String { name }
  }

  static let parseCases = [
    ParseCase(
      name: "heading",
      text: "## Fonts",
      blocks: [.heading(level: 2, text: "Fonts")]),
    ParseCase(
      name: "header row, separator skipped, body row",
      text: "| Library | Version | Licence |\n|---|---|---|\n| okio | 3.9 | Apache-2.0 |",
      blocks: [
        .tableRow(cells: ["Library", "Version", "Licence"], isHeader: true),
        .tableRow(cells: ["okio", "3.9", "Apache-2.0"], isHeader: false),
      ]),
    ParseCase(
      name: "a second table starts with its own header",
      text: "| A | B |\n|---|---|\n| 1 | 2 |\n\n| C | D |\n|---|---|",
      blocks: [
        .tableRow(cells: ["A", "B"], isHeader: true),
        .tableRow(cells: ["1", "2"], isHeader: false),
        .tableRow(cells: ["C", "D"], isHeader: true),
      ]),
    ParseCase(
      name: "list items",
      text: "- Inter: Copyright\n* Bricolage",
      blocks: [.listItem("Inter: Copyright"), .listItem("Bricolage")]),
    ParseCase(
      name: "fence keeps indentation and markup inside",
      text: "```text\n## not a heading\n    indented\n```\nafter",
      blocks: [.code("## not a heading\n    indented"), .paragraph("after")]),
    ParseCase(
      name: "comment markers are not drawn",
      text: "<!-- navia:begin -->\n## Fonts\n<!-- navia:end -->",
      blocks: [.heading(level: 2, text: "Fonts")]),
    ParseCase(
      name: "paragraph with inline bold",
      text: "Uses **bold** and `code`.\nSecond line\n\nNext",
      blocks: [.paragraph("Uses **bold** and `code`.\nSecond line"), .paragraph("Next")]),
  ]

  @Test("should cut the notices into blocks", arguments: parseCases)
  func parses(_ testCase: ParseCase) {
    #expect(LicenceBlocks.parse(testCase.text) == testCase.blocks)
  }

  @Test("should cut a long fence into runs of at most 40 lines")
  func cutsALongFence() {
    let body = (1...90).map { "line \($0)" }.joined(separator: "\n")

    let blocks = LicenceBlocks.parse("```\n\(body)\n```")

    #expect(blocks.count == 3)
    #expect(
      blocks.map { if case .code(let text) = $0 { text } else { "" } }.joined(separator: "\n")
        == body)
  }

}

@MainActor
struct LicencesScreenTests {
  @Test("should turn bold and code into runs and keep plain text plain")
  func attributesInline() {
    let bold = LicencesScreen.attributed("a **b** c", linkColor: .blue)
    let plain = LicencesScreen.attributed("a b c", linkColor: .blue)

    #expect(String(bold.characters) == "a b c")
    #expect(
      bold.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    #expect(plain.runs.count == 1)
  }

  @Test("should draw every block under the title and the introduction")
  func drawsBlocks() throws {
    let tree = try LicencesScreen(
      blocks: [.heading(level: 2, text: "First"), .paragraph("Second")], onBack: {}
    ).inspect()

    _ = try tree.find(text: L10n.string(.settingsAboutLicences))
    _ = try tree.find(text: L10n.string(.licencesIntro))
    _ = try tree.find(text: "First")
    _ = try tree.find(text: "Second")
  }

  @Test("should word the headings and columns it knows from the app's strings")
  func wordsHeadingsAndColumns() throws {
    let tree = try LicencesScreen(
      blocks: [
        .heading(level: 2, text: "Rust crates of navia"),
        .tableRow(cells: ["Crate", "Version", "Licence", "Copyright"], isHeader: true),
        .tableRow(cells: ["Library", "1.0", "MIT"], isHeader: false),
      ], onBack: {}
    ).inspect()

    _ = try tree.find(text: L10n.string(.licencesSectionRust))
    _ = try tree.find(text: L10n.string(.licencesColumnPackage))
    _ = try tree.find(text: L10n.string(.licencesColumnCopyright))
    // A body cell is shown as the file has it
    _ = try tree.find(text: "Library")
  }
}
