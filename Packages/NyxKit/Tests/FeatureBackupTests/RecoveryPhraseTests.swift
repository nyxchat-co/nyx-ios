import CryptoKit
import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import FeatureBackup

/// nyx-android's `RecoveryPhraseTest`, over its own `recovery_phrase_fixture.json`: the same
/// phrases, the same refused texts, the same word list. The keys the phrases derive are checked in
/// `NaviaArgon2KdfTests`, which has Navia's Argon2id.
@Suite
struct RecoveryPhraseTests {
  struct Fixture: Decodable {
    struct Vector: Decodable {
      let entropy: String
      let phrase: String
    }
    struct Reject: Decodable {
      let phrase: String
      let problem: String
      let position: Int?
    }
    struct Accept: Decodable {
      let phrase: String
      let canonical: String
    }

    let wordlistSha256: String
    let vectors: [Vector]
    let rejects: [Reject]
    let accepts: [Accept]

    enum CodingKeys: String, CodingKey {
      case wordlistSha256 = "wordlist_sha256"
      case vectors, rejects, accepts
    }
  }

  private let wordlist = RecoveryWordlist.bundled
  private let fixture: Fixture

  init() throws {
    fixture = try JSONDecoder().decode(
      Fixture.self, from: Fixtures.data("recovery_phrase_fixture.json"))
  }

  private static func bytes(_ hex: String) -> [UInt8] {
    stride(from: 0, to: hex.count, by: 2).map { offset in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16) ?? 0
    }
  }

  private func parsed(_ text: String) -> RecoveryPhrase? {
    if case .success(let phrase) = wordlist.parse(text) { phrase } else { nil }
  }

  @Test("the list is the BIP-39 English one, with its licence beside it")
  func listIsBip39() throws {
    let list = Data(Bip39Wordlist.fileText.utf8)
    let licence = try String(
      contentsOf: RecoveryWordlist.resource("bip39_english_license"), encoding: .utf8)

    let digest = SHA256.hash(data: list).map { String(format: "%02x", $0) }.joined()
    #expect(digest == fixture.wordlistSha256)
    #expect(licence.contains("Permission is hereby granted"))
  }

  @Test("THIRD_PARTY_NOTICES.md carries the list's licence")
  func noticesCarryTheLicence() throws {
    let licence = try String(
      contentsOf: RecoveryWordlist.resource("bip39_english_license"), encoding: .utf8)
    let notices = try String(
      contentsOf: URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "THIRD_PARTY_NOTICES.md"),
      encoding: .utf8)

    #expect(notices.contains(licence.trimmingCharacters(in: .newlines)))
  }

  @Test("each entropy makes its phrase, and the phrase reads back as itself")
  func vectors() {
    for vector in fixture.vectors {
      let entropy = SecretBytes(copying: Self.bytes(vector.entropy))
      let phrase = wordlist.phrase(entropy: entropy)

      #expect(phrase.canonical() == vector.phrase)
      #expect(parsed(vector.phrase)?.canonical() == vector.phrase)
    }
  }

  @Test("a new phrase is twelve words that pass the checksum")
  func newPhrasesAreValid() {
    let phrases = (0..<20).map { _ in wordlist.newPhrase().canonical() }

    #expect(Set(phrases).count == phrases.count)
    #expect(phrases.allSatisfy { parsed($0)?.canonical() == $0 })
  }

  @Test("a text that is no phrase is refused in the order count, word, checksum")
  func rejects() {
    for reject in fixture.rejects {
      let expected: PhraseProblem =
        switch reject.problem {
        case "word_count": .wordCount
        case "unknown_word": .unknownWord(position: reject.position ?? 0)
        default: .checksum
        }
      guard case .failure(let problem) = wordlist.parse(reject.phrase) else {
        Issue.record("\(reject.problem) was accepted")
        continue
      }
      #expect(problem == expected)
    }
  }

  @Test("case and any white space are folded into the canonical phrase")
  func untidyTextIsCanonical() {
    for accept in fixture.accepts {
      #expect(parsed(accept.phrase)?.canonical() == accept.canonical)
    }
  }

  @Test("the typed word is compared without case or padding, at its position only")
  func hasWord() {
    let phrase = parsed(fixture.vectors[1].phrase)

    #expect(phrase?.hasWord(at: 1, typed: " LEGAL\t") == true)
    #expect(phrase?.hasWord(at: 12, typed: "yellow") == true)
    #expect(phrase?.hasWord(at: 2, typed: "legal") == false)
    #expect(phrase?.hasWord(at: 2, typed: "winne") == false)
    #expect(phrase?.hasWord(at: 2, typed: "") == false)
    #expect(phrase?.hasWord(at: 0, typed: "legal") == false)
    #expect(phrase?.hasWord(at: 13, typed: "legal") == false)
  }

  @Test("a wiped phrase has no words, and a phrase never prints them")
  func wipedPhraseIsEmpty() {
    let phrase = parsed(fixture.vectors[0].phrase)

    #expect(phrase?.words.count == 12)
    #expect(phrase.map { "\($0)" } == "RecoveryPhrase(12 words)")
    phrase?.wipe()
    #expect(phrase?.words.isEmpty == true)
    #expect(phrase?.canonical() == "")
    #expect(phrase?.hasWord(at: 1, typed: "abandon") == false)
  }

  @Test(
    "the list offers the words that start with the typed letters, in list order and up to the limit",
    arguments: [
      ("ab", 4, ["abandon", "ability", "able", "about"]),
      ("AB", 2, ["abandon", "ability"]),
      ("zo", 4, ["zone", "zoo"]),
      ("abx", 4, []),
      ("", 4, []),
    ] as [(String, Int, [String])])
  func suggestions(prefix: String, limit: Int, expected: [String]) {
    #expect(wordlist.startingWith(prefix, limit: limit) == expected)
  }
}
