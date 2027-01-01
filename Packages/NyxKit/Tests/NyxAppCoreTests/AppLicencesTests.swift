import Foundation
import Testing

@testable import FeatureSettings
@testable import NyxAppCore

struct AppLicencesTests {
  @Test("should hold the notices of the app, then the texts of go-pt's modules")
  func holdsNoticesAndGoTexts() throws {
    let text = AppLicences.text
    let notices = try #require(text.range(of: "# Third-party notices"))
    let goTexts = try #require(text.range(of: "github.com/pion/dtls/v3 v3.1.14 (MIT)\n"))

    #expect(notices.lowerBound == text.startIndex)
    #expect(goTexts.lowerBound > notices.upperBound)
  }

  private static let notices = LicenceBlocks.parse(AppLicences.text)

  /// The headings that are names of products and licences, the same in every language.
  private static let keptHeadings =
    #"GRDB\.swift .+|SQLCipher .+|Tabler Icons|Signal-iOS|LiveKit .+|MIT|MIT-0|Apache-2\.0( LLVM exception)?"#
    + #"|BSD-[23]-Clause|ISC|Zlib|0BSD|Unicode-3\.0|MPL-2\.0|CC0-1\.0|Unlicense|BSL-1\.0"#
    + #"|CDLA-Permissive-2\.0"#

  /// What a licence asks to be said, besides the copyright lines and the licence texts.
  private static let requiredNotices = [
    "OpenSSL 3.5 (Apache-2.0)",
    "Where a crate offers a choice of licences, Nyx uses it under the permissive one.",
    "their source is at <https://crates.io>",
    "Navia itself is under the AGPL-3.0",
    "SPDX-License-Identifier: AGPL-3.0-only",
    "Copyright 2025 Signal Messenger, LLC.",
    "under the BSD 3-Clause licence of the WebRTC project",
    "Its NOTICE reads: Copyright 2023 LiveKit, Inc.",
    "SIL Open Font License, Version 1.1",
    "each text applies with that holder's name",
  ]

  @Test("should word or keep every heading, and word every column")
  func headingsAndColumns() throws {
    let keptHeading = try Regex(Self.keptHeadings)
    var unnamed: [String] = []
    for block in Self.notices {
      switch block {
      case .heading(let level, let text) where level > 1:
        let kept = text.wholeMatch(of: keptHeading) != nil
        if LicenceBlocks.headingKey(text) == nil && !kept { unnamed.append(text) }
      case .tableRow(let cells, isHeader: true):
        unnamed += cells.filter { LicenceBlocks.columnKey($0) == nil }
      default: break
      }
    }

    #expect(unnamed.isEmpty)
  }

  @Test("should leave out only the title and the named notes for a reader of the repository")
  func leavesOutOnlyTheNotes() {
    let paragraphs = Self.notices.compactMap { block -> String? in
      if case .paragraph(let text) = block { text } else { nil }
    }
    for note in LicenceBlocks.readerNotes {
      #expect(paragraphs.filter { $0.hasPrefix(note) }.count == 1, "\(note)")
    }

    #expect(
      Self.notices.count - AppLicences.blocks.count == LicenceBlocks.readerNotes.count + 1)
  }

  @Test("should draw every copyright line and every notice a licence asks for")
  func drawsRequiredNotices() {
    let all = Self.words(Self.notices)
    let drawn = Self.words(AppLicences.blocks)

    for copyright in ["Copyright", "©"] {
      #expect(
        drawn.components(separatedBy: copyright).count
          == all.components(separatedBy: copyright).count)
    }
    for notice in Self.requiredNotices {
      #expect(drawn.contains(notice), "\(notice)")
    }
  }

  /// The text of `blocks`, a paragraph's lines joined as the screen wraps them anew.
  private static func words(_ blocks: [LicenceBlock]) -> String {
    blocks.map { block -> String in
      switch block {
      case .heading(_, let text), .listItem(let text), .code(let text): text
      case .paragraph(let text): text.replacingOccurrences(of: "\n", with: " ")
      case .tableRow(let cells, _): cells.joined(separator: " ")
      }
    }.joined(separator: "\n")
  }

  @Test("should cut the text into blocks the screen draws one by one")
  func blocksAreSmall() {
    #expect(AppLicences.blocks.count > 1_000)
    #expect(
      AppLicences.blocks.allSatisfy {
        if case .code(let text) = $0 { return text.split(separator: "\n").count <= 40 }
        return true
      })
  }
}
