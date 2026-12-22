import Foundation
import Testing

@testable import NyxL10n

/// The root of the nyx-ios repository, for the files the tests read from the source tree through
/// `#filePath`, like `Fixtures`.
let repositoryRoot = URL(filePath: #filePath)
  .deletingLastPathComponent()  // Tests/NyxL10nTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // Packages/NyxLogic
  .deletingLastPathComponent()  // Packages
  .deletingLastPathComponent()  // the repository

/// The languages the app ships besides English.
let translatedLanguages = AppLanguage.allCases.filter { $0 != .english }

/// A localizer on the built catalog with defaults of its own, so a test that picks a language
/// changes nothing another test sees.
func isolatedLocalizer(systemLanguages: [String] = []) throws -> Localizer {
  let suite = "NyxL10nTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  return Localizer(defaults: defaults, systemLanguages: { systemLanguages })
}

/// A string catalog (`.xcstrings`) as JSON.
struct Catalog: Decodable {
  struct Entry: Decodable {
    var localizations: [String: Localization]?
    var shouldTranslate: Bool?
  }

  struct Localization: Decodable {
    var stringUnit: StringUnit?
    var variations: Variations?
  }

  struct Variations: Decodable {
    var plural: [String: Variant]?
  }

  struct Variant: Decodable {
    var stringUnit: StringUnit
  }

  struct StringUnit: Decodable {
    var state: String
    var value: String
  }

  var sourceLanguage: String
  var strings: [String: Entry]

  /// The catalog at `path`, relative to the repository.
  static func load(_ path: String) throws -> Catalog {
    let data = try Data(contentsOf: repositoryRoot.appending(path: path))
    return try JSONDecoder().decode(Catalog.self, from: data)
  }

  /// `Localizable.xcstrings` of NyxL10n.
  static func localizable() throws -> Catalog {
    try load("Packages/NyxLogic/Sources/NyxL10n/Resources/Localizable.xcstrings")
  }
}

/// A format placeholder: its argument position, counted from 1, and its type (`@` or `lld`).
struct Placeholder: Hashable, CustomStringConvertible {
  var position: Int
  var type: String

  var description: String { "%\(position)$\(type)" }

  /// The placeholders of `format`, in argument order; `%%` is not one. A conversion other than
  /// `@` and `lld` is kept with its letter, so a test can spot an Android `%s` or `%d` left over.
  static func all(in format: String) -> [Placeholder] {
    var next = 1
    var placeholders: [Placeholder] = []
    for match in format.matches(of: #/%(?:(\d+)\$)?(lld|@|%|[a-zA-Z])/#) {
      let type = String(match.output.2)
      if type == "%" { continue }
      let position = match.output.1.flatMap { Int($0) } ?? next
      next = position + 1
      placeholders.append(Placeholder(position: position, type: type))
    }
    return placeholders.sorted { $0.position < $1.position }
  }
}
