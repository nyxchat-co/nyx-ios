import Foundation
import Testing

@testable import NyxTor

/// go-pt's licences ship with it, and the repository's notices list the same modules.
struct TorLicensesTests {
  private let repositoryRoot = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  private func read(_ name: String) throws -> String {
    let file = try #require(TorLicenses.files.first { $0.lastPathComponent == name })
    return try String(contentsOf: file, encoding: .utf8)
  }

  /// The `| module | version | licence | linked |` rows of go-pt's table.
  private func modules(of table: String) -> [(module: String, version: String, licence: String)] {
    table.split(separator: "\n").compactMap { line in
      let cells = line.split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
      guard cells.count == 6, cells[1].contains("."), cells[2].hasPrefix("v") else { return nil }
      return (cells[1], cells[2], cells[3])
    }
  }

  @Test("the list and the texts of go-pt's modules are bundled")
  func bundled() throws {
    #expect(
      TorLicenses.files.map(\.lastPathComponent)
        == ["GoPT-LICENSES.md", "GoPT-LICENSE-TEXTS.txt"]
        .sorted())
    let list = try read("GoPT-LICENSES.md")
    let texts = try read("GoPT-LICENSE-TEXTS.txt")
    let rows = modules(of: list)

    #expect(!rows.isEmpty)
    #expect(list.contains("covers the \(rows.count) modules"))
    for row in rows {
      #expect(texts.contains("\n\(row.module) \(row.version) (\(row.licence))\n"), "\(row.module)")
    }
    // A module's text is in its section: Snowflake's BSD-3-Clause and webtunnel's MIT
    #expect(texts.contains("Redistribution and use in source and binary forms"))
    #expect(texts.contains("Permission is hereby granted, free of charge"))
    #expect(texts.contains("Apache License"))
  }

  @Test("no GPL, LGPL or AGPL text is bundled: Nyx ships no Lyrebird and no IPtProxy")
  func noCopyleft() throws {
    let texts = try read("GoPT-LICENSE-TEXTS.txt")

    for marker in ["GNU GENERAL PUBLIC LICENSE", "GNU LESSER GENERAL PUBLIC LICENSE", "GNU AFFERO"]
    {
      #expect(!texts.contains(marker), "\(marker)")
    }
    #expect(!texts.localizedCaseInsensitiveContains("lyrebird"))
  }

  @Test("THIRD_PARTY_NOTICES.md lists every module of go-pt with its version and licence")
  func notices() throws {
    let notices = try String(
      contentsOf: repositoryRoot.appending(path: "THIRD_PARTY_NOTICES.md"), encoding: .utf8)

    for row in modules(of: try read("GoPT-LICENSES.md")) {
      #expect(
        notices.contains("| \(row.module) | \(row.version) | \(row.licence) |"), "\(row.module)")
    }
    #expect(notices.contains("GoPT-LICENSE-TEXTS.txt"))
  }
}
