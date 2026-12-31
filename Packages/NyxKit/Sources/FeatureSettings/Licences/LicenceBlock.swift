import Foundation
import NyxL10n

/// One piece of the notices the licences screen draws, cut from the Markdown subset of
/// `THIRD_PARTY_NOTICES.md`: headings, pipe tables, list items, fenced code and paragraphs.
public enum LicenceBlock: Equatable, Sendable {
  case heading(level: Int, text: String)
  case tableRow(cells: [String], isHeader: Bool)
  case listItem(String)
  case code(String)
  case paragraph(String)
}

public enum LicenceBlocks {
  /// A fenced licence text of hundreds of lines is cut into runs of this many, so that no block is
  /// one text the layout has to take at once.
  static let maxCodeLines = 40

  /// The notes of the file for a reader of the repository (build commands, file paths, versions),
  /// each by how it begins. None holds a copyright line or a notice a licence asks for. A paragraph
  /// that is not named here is shown, so a new or reworded one is never left out unseen.
  static let readerNotes = [
    "The Nyx iOS app is under the GNU Affero General Public License",
    "The Swift packages the app resolves",
    "The SQLite toolkit of the app's database",
    "The encrypted SQLite of the app's database",
    "The 2048 words of the backup's recovery phrase",
    "The emoji of the full reaction picker",
    "The icons of the app",
    "The Snowflake (BSD-3-Clause) and webtunnel (MIT) bridge clients",
  ]

  /// What the screen draws of the file: everything but its title, for which the screen has its own
  /// title and introduction, and the notes for a reader of the repository.
  public static func shown(_ blocks: [LicenceBlock]) -> [LicenceBlock] {
    blocks.filter { block in
      switch block {
      case .heading(level: 1, text: "Third-party notices"): false
      case .paragraph(let text): !readerNotes.contains { text.hasPrefix($0) }
      default: true
      }
    }
  }

  /// The text of the app's language for a heading of the file; nil for the name of a product or a
  /// licence, shown as it is.
  static func headingKey(_ heading: String) -> L10nKey? {
    switch heading {
    case "Native code: Navia": .licencesSectionNative
    case "Rust crates of navia": .licencesSectionRust
    case "Go modules of go-pt": .licencesSectionGo
    case "Fonts": .licencesSectionFonts
    case "BIP-39 English word list": .licencesSectionWordList
    case "Unicode emoji data": .licencesSectionEmoji
    case "Licence texts": .licencesSectionTexts
    case "Licence texts of the Go modules": .licencesSectionGoTexts
    default: nil
    }
  }

  /// The text of the app's language for a column header of the file's tables.
  static func columnKey(_ header: String) -> L10nKey? {
    switch header {
    case "Library": .licencesColumnLibrary
    case "Crate", "Module": .licencesColumnPackage
    case "Version": .licencesColumnVersion
    case "Licence": .licencesColumnLicence
    case "Copyright": .licencesColumnCopyright
    default: nil
    }
  }

  public static func parse(_ text: String) -> [LicenceBlock] {
    var parser = Parser()
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      parser.feed(line)
    }
    parser.finish()
    return parser.blocks
  }

  private struct Parser {
    var blocks: [LicenceBlock] = []
    private var paragraph: [String] = []
    private var code: [Substring]?
    private var inTable = false

    mutating func feed(_ line: Substring) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if code != nil {
        if trimmed.hasPrefix("```") { endCode() } else { code?.append(line) }
        return
      }
      if trimmed.hasPrefix("```") {
        endParagraph()
        inTable = false
        code = []
        return
      }
      // The markers of the generated parts are comments, which Markdown does not show
      if trimmed.isEmpty || (trimmed.hasPrefix("<!--") && trimmed.hasSuffix("-->")) {
        endParagraph()
        inTable = false
        return
      }
      let hashes = trimmed.prefix { $0 == "#" }.count
      if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
        endParagraph()
        inTable = false
        blocks.append(
          .heading(
            level: hashes, text: trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)))
        return
      }
      if trimmed.hasPrefix("|") {
        endParagraph()
        let cells = Self.cells(of: trimmed)
        if !cells.isEmpty, cells.allSatisfy(Self.isSeparatorCell) { return }
        blocks.append(.tableRow(cells: cells, isHeader: !inTable))
        inTable = true
        return
      }
      inTable = false
      if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
        endParagraph()
        blocks.append(.listItem(String(trimmed.dropFirst(2))))
      } else {
        paragraph.append(trimmed)
      }
    }

    mutating func finish() {
      if code != nil { endCode() }
      endParagraph()
    }

    private mutating func endParagraph() {
      guard !paragraph.isEmpty else { return }
      blocks.append(.paragraph(paragraph.joined(separator: "\n")))
      paragraph = []
    }

    private mutating func endCode() {
      let lines = code ?? []
      code = nil
      for start in stride(from: 0, to: lines.count, by: LicenceBlocks.maxCodeLines) {
        let run = lines[start..<min(start + LicenceBlocks.maxCodeLines, lines.count)]
        blocks.append(.code(run.joined(separator: "\n")))
      }
    }

    private static func cells(of row: String) -> [String] {
      var parts = row.split(separator: "|", omittingEmptySubsequences: false).dropFirst()
      if parts.last.map({ $0.allSatisfy(\.isWhitespace) }) == true { parts = parts.dropLast() }
      return parts.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isSeparatorCell(_ cell: String) -> Bool {
      !cell.isEmpty && cell.allSatisfy { $0 == "-" || $0 == ":" }
    }
  }
}
