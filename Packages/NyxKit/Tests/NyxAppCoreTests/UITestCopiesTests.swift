import Foundation
import NyxDesignSystem
import NyxFixtures
import Testing

@testable import NyxAppCore
@testable import NyxL10n

/// The copies the UI tests keep of what they cannot import (`NyxUITests/Support`, `Fixtures`), each
/// held to its source: every launch argument of `LaunchHook` to `UITestLaunch`'s, every identifier
/// of `TestTag` to the one of NyxDesignSystem's `NyxTestTags` under the same name, every text of
/// `UIText` to the source its doc line names, and the directory fixture the UI test bundle carries
/// to NyxCore's. The UI test files are read from the source tree, as `EntitlementsTests` reads the
/// app's, so a copy that drifts, or a new one with no source, fails here rather than as a UI test
/// that cannot find its element.
@Suite
struct UITestCopiesTests {
  static let appUnderTest = "NyxUITests/Support/AppUnderTest.swift"
  static let uiText = "NyxUITests/Support/UIText.swift"
  static let uiDirectoryFixture = "NyxUITests/Fixtures/directory_fixture.json"
  static let directoryFixture = "Packages/NyxCore/Tests/Fixtures/directory_fixture.json"

  @Test("every launch argument the UI tests pass is the launch hook's")
  func launchArgumentsAreTheHooks() throws {
    let copies = try Self.declarations(of: "LaunchHook", in: Self.appUnderTest)
    let hook = [
      "uiTestArgument": UITestLaunch.uiTestArgument,
      "freshStartArgument": UITestLaunch.freshStartArgument,
      "pinFailuresArgument": UITestLaunch.pinFailuresArgument,
      "seedChatArgument": UITestLaunch.seedChatArgument,
      "stagedShareArgument": UITestLaunch.stagedShareArgument,
      "directoryEnvironmentKey": UITestLaunch.directoryEnvironmentKey,
    ]

    #expect(copies.map(\.name).sorted() == hook.keys.sorted())
    for copy in copies {
      #expect(copy.value == hook[copy.name], "\(copy.name)")
    }
  }

  @Test("every test tag the UI tests find is NyxTestTags' under the same name")
  func testTagsAreNyxTestTags() throws {
    let copies = try Self.declarations(of: "TestTag", in: Self.appUnderTest)
    let tags = [
      "newConversationFab": NyxTestTags.newConversationFab,
      "newWhistleFab": NyxTestTags.newWhistleFab,
      "sendMessageFab": NyxTestTags.sendMessageFab,
      "pinKeyBackspace": NyxTestTags.pinKeyBackspace,
      "orgDirectorySearch": NyxTestTags.orgDirectorySearch,
      "orgDirectoryList": NyxTestTags.orgDirectoryList,
      "orgDetailStartWhistle": NyxTestTags.orgDetailStartWhistle,
      "transferPasteCode": NyxTestTags.transferPasteCode,
      "transferUseCode": NyxTestTags.transferUseCode,
      "startWhistleMessage": NyxTestTags.startWhistleMessage,
      "startWhistleSend": NyxTestTags.startWhistleSend,
    ]

    #expect(!copies.isEmpty)
    for copy in copies {
      #expect(tags[copy.name] != nil, "\(copy.name) is no NyxTestTags name")
      #expect(copy.value == tags[copy.name], "\(copy.name)")
    }
    // The PIN key's identifier, built from the digit as NyxTestTags builds it
    let code = try Self.source(Self.appUnderTest)
    let pinKey = try #require(
      code.firstMatch(of: /static func pinKey\(_ digit: Character\) -> String \{ "([^"]*)" \}/))
    #expect(
      String(pinKey.output.1).replacing(/\\\(\w+\)/, with: "7") == NyxTestTags.pinKey("7"))
  }

  @Test("every text the UI tests find is the source its doc line names")
  func textsAreTheirSources() throws {
    let copies = try Self.declarations(of: "UIText", in: Self.uiText)
    let english = try Self.localizer()
    let fixture = try Self.fixtureTexts()

    #expect(copies.count == (try Self.source(Self.uiText)).matches(of: /static let\s/).count)
    for copy in copies {
      if let source = copy.doc.wholeMatch(of: /`([a-z0-9_]+)`(.*)/) {
        let key = try #require(L10nKey(rawValue: String(source.output.1)), "\(copy.name)")
        let qualifier = String(source.output.2)
        switch qualifier {
        case "":
          #expect(copy.value == english.string(key, in: .english, arguments: []), "\(copy.name)")
        case " in Serbian":
          #expect(copy.value == english.string(key, in: .serbian, arguments: []), "\(copy.name)")
        case let part where part.hasPrefix(", "):
          let text = english.string(key, in: .english, arguments: [])
          #expect(text.contains(copy.value), "\(copy.name): \(text)")
        default:
          Issue.record("\(copy.name): no rule for \"\(qualifier)\"")
        }
      } else if let source = copy.doc.wholeMatch(of: /.*`UITestLaunch\.(\w+)`/) {
        let seeded = [
          "seedPeerName": UITestLaunch.seedPeerName,
          "seedPeerMessage": UITestLaunch.seedPeerMessage,
        ]
        #expect(copy.value == seeded[String(source.output.1)], "\(copy.name)")
      } else if let source = copy.doc.wholeMatch(of: /`AppLanguage\.(\w+)\.displayName`/) {
        let language = try #require(
          AppLanguage.allCases.first { "\($0)" == source.output.1 }, "\(copy.name)")
        #expect(copy.value == language.displayName, "\(copy.name)")
      } else if copy.section == "The directory fixture (`directory_fixture.json`)" {
        let matches = fixture.names.filter { $0.contains(copy.value) }
        #expect(
          fixture.values.contains(copy.value) || matches.count == 1,
          "\(copy.name) is not in the fixture")
      } else {
        Issue.record("\(copy.name): no source named in \"\(copy.doc)\"")
      }
    }
  }

  @Test("the wrong PIN message the UI tests find is `login_pin_attempts_remaining`")
  func incorrectPinIsTheCatalogs() throws {
    let copy = try #require(
      try Self.source(Self.uiText).firstMatch(
        of: /static func incorrectPin\(remaining: Int\) -> String \{\s*"([^"]*)"\s*\}/))
    let english = try Self.localizer()

    #expect(
      String(copy.output.1).replacing("\\(remaining)", with: "3")
        == english.plural(.loginPinAttemptsRemaining, count: 3, in: .english))
  }

  @Test("the directory fixture the UI test bundle carries is NyxCore's, byte for byte")
  func directoryFixtureIsNyxCores() throws {
    let root = AppSources.repositoryRoot
    let copy = try Data(contentsOf: root.appending(path: Self.uiDirectoryFixture))
    let source = try Data(contentsOf: root.appending(path: Self.directoryFixture))

    #expect(!copy.isEmpty)
    #expect(copy == source)
  }

  // MARK: - Reading the copies

  /// A `static let` of a UI test file: its name, its value, the doc line above it and the
  /// comment of the section it is in.
  struct Copy {
    var name: String
    var value: String
    var doc: String
    var section: String
  }

  /// The `static let` string constants of the top-level enum `type` in the file at `path`.
  static func declarations(of type: String, in path: String) throws -> [Copy] {
    var copies: [Copy] = []
    var inside = false
    var doc: [String] = []
    var section = ""
    for line in try source(path).split(separator: "\n", omittingEmptySubsequences: false) {
      if line.hasPrefix("enum \(type) ") {
        inside = true
        continue
      }
      guard inside else { continue }
      if line == "}" { break }
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("///") {
        doc.append(trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces))
      } else if trimmed.hasPrefix("//") {
        section = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
        doc = []
      } else if let constant = trimmed.wholeMatch(of: /static let (\w+) = "((?:[^"\\]|\\.)*)"/) {
        copies.append(
          Copy(
            name: String(constant.output.1), value: unescaped(String(constant.output.2)),
            doc: doc.joined(separator: " "), section: section))
        doc = []
      } else {
        doc = []
      }
    }
    #expect(inside, "no enum \(type) in \(path)")
    return copies
  }

  /// The text of the file at `path`, relative to the repository.
  static func source(_ path: String) throws -> String {
    try String(contentsOf: AppSources.repositoryRoot.appending(path: path), encoding: .utf8)
  }

  /// `literal`, the inside of a Swift string literal, with its escapes read.
  static func unescaped(_ literal: String) -> String {
    literal.replacing(/\\(.)/) { String($0.output.1) }
  }

  /// A localizer on the built catalog, over defaults of its own.
  static func localizer() throws -> Localizer {
    let defaults = try #require(UserDefaults(suiteName: "UITestCopiesTests.\(UUID().uuidString)"))
    return Localizer(defaults: defaults, systemLanguages: { [] })
  }

  /// The organisations' names, and every text of the signed directory fixture.
  static func fixtureTexts() throws -> (names: [String], values: Set<String>) {
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(DirectoryFixture.directoryBody().utf8))
        as? [String: Any])
    let orgs = try #require(document["orgs"] as? [[String: Any]])
    var values: Set<String> = []
    for org in orgs {
      for case let text as String in org.values { values.insert(text) }
    }
    return (orgs.compactMap { $0["name"] as? String }, values)
  }
}
