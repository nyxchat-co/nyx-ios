import Foundation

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
      if trimmed.isEmpty {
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
