import Foundation
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// Every search mark is `SearchHighlight`: the content colour, semibold, a faint wash of that same
/// colour. The sources keep no second mark style, and nothing of the accent or the tint in it.
@MainActor
struct SearchHighlightTests {
  private static let sources = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: "Sources", directoryHint: .isDirectory)

  private func swiftFiles() throws -> [URL] {
    let walker = try #require(
      FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
    return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
  }

  private func code(_ file: URL) throws -> String {
    try String(contentsOf: file, encoding: .utf8)
      .split(separator: "\n", omittingEmptySubsequences: false)
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
      .joined(separator: "\n")
  }

  @Test("a highlighted name marks its matches in the content colour over a faint wash of it")
  func markIsContent() {
    let theme = NyxPalette.dark
    let attributed = HighlightedText.attributed(
      "Saša i saša", searchQuery: "sasa", color: theme.contentSecondary, mark: theme.content,
      contentColor: theme.content, markFont: .body)

    let marks = attributed.runs.filter { $0.backgroundColor != nil }
    #expect(marks.count == 2)
    #expect(marks.allSatisfy { $0.foregroundColor == theme.content.copy(alpha: 1).color })
    #expect(marks.allSatisfy { $0.backgroundColor == theme.content.copy(alpha: 0.14).color })
  }

  @Test("the current match is a step stronger than the others")
  func currentIsStronger() {
    let content = NyxPalette.dark.content
    let plain = SearchHighlight.attributes(content: content, font: .body)
    let current = SearchHighlight.attributes(content: content, font: .body, isCurrent: true)

    #expect(plain.backgroundColor == content.copy(alpha: 0.14).color)
    #expect(current.backgroundColor == content.copy(alpha: 0.28).color)
  }

  @Test("no source outside SearchHighlight sets a background on an attributed run")
  func noSecondMarkStyle() throws {
    let offenders = try swiftFiles()
      .filter { $0.lastPathComponent != "SearchHighlight.swift" }
      .filter {
        // A UIView's own background is not an attributed run's
        try code($0).split(separator: "\n").contains {
          $0.contains(".backgroundColor =") && !$0.contains("view.backgroundColor")
        }
      }
      .map(\.lastPathComponent)

    #expect(offenders.isEmpty, "marks drawn by hand in \(offenders); use SearchHighlight")
  }

  @Test("the palette has no highlight colour, and the mark never reads the accent or the tint")
  func noHighlightColour() throws {
    let palette = try code(Self.sources.appending(path: "NyxDesignSystem/Tokens/NyxPalette.swift"))
    #expect(!palette.contains("highlight"))

    let mark = try code(
      Self.sources.appending(path: "NyxDesignSystem/Components/SearchHighlight.swift"))
    for forbidden in ["accent", "tint", "mist", "NyxColor(argb"] {
      #expect(!mark.contains(forbidden), "SearchHighlight reads \(forbidden)")
    }
    #expect(mark.contains(".semiBold"))
  }

  @Test("the search field's caret and handles take the content colour")
  func fieldTint() throws {
    let field = try code(
      Self.sources.appending(path: "NyxDesignSystem/Components/GlassTextField.swift"))
    #expect(field.contains(".tint(theme.colors.content.color)"))
  }
}
