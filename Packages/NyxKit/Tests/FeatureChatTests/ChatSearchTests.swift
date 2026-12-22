import Foundation
import NyxDomain
import SwiftUI
import Testing

@testable import FeatureChat

/// The matching of the in-conversation search: nyx-android's `ChatSearchTest`, each case under its
/// name. Kotlin's inclusive ranges (`3..6`) read as half-open ones here (`3..<7`), and its `\uXXXX`
/// escapes are kept, so a case holds the same code units the original does.
@Suite
struct ChatSearchTests {
  @Test("matches ignore case and diacritics in both directions")
  func matchesIgnoreCaseAndDiacriticsInBothDirections() {
    #expect(ChatSearch.matches("Caf\u{00E9} M\u{00FC}nster", query: "CAFE"))
    #expect(ChatSearch.matches("cafe", query: "caf\u{00E9}"))
    #expect(ChatSearch.matches("\u{0160}kola", query: "skola"))
    #expect(!ChatSearch.matches("hello", query: "world"))
    #expect(!ChatSearch.matches("hello", query: ""))
  }

  @Test("ranges point at the original characters, accents included")
  func rangesPointAtTheOriginalCharactersAccentsIncluded() {
    let ranges = ChatSearch.matchRanges("Un caf\u{00E9}, un CAF\u{00C9}", query: "cafe")

    #expect(ranges == [3..<7, 12..<16])
  }

  @Test("ranges of a decomposed accent cover the base letter and its mark")
  func rangesOfADecomposedAccentCoverTheBaseLetterAndItsMark() {
    // "e" + U+0301 is two chars in the original but one letter
    #expect(ChatSearch.matchRanges("cafe\u{0301}!", query: "cafe") == [0..<5])
  }

  @Test("ranges after an emoji are offset by its two chars")
  func rangesAfterAnEmojiAreOffsetByItsTwoChars() {
    #expect(ChatSearch.matchRanges("\u{1F44D} caf\u{00E9}", query: "cafe") == [3..<7])
  }

  @Test("Hangul syllables are never taken apart")
  func hangulSyllablesAreNeverTakenApart() {
    #expect(!ChatSearch.matches("\u{D55C}", query: "\u{D558}"))  // 한 does not contain 하
    #expect(ChatSearch.matches("\u{D55C}\u{AD6D}\u{C5B4}", query: "\u{D55C}\u{AD6D}"))
    #expect(
      ChatSearch.matchRanges("\u{D55C}\u{AD6D}\u{C5B4}", query: "\u{D55C}\u{AD6D}") == [0..<2])
    #expect(ChatSearch.matchRanges("\u{D55C}", query: "\u{D558}").isEmpty)
  }

  @Test("kana keep their dakuten")
  func kanaKeepTheirDakuten() {
    #expect(!ChatSearch.matches("\u{304B}\u{304E}", query: "\u{304B}\u{304D}"))  // かぎ is not かき
    #expect(ChatSearch.matches("\u{304B}\u{304D}", query: "\u{304B}\u{304D}"))
    #expect(!ChatSearch.matches("\u{30D1}\u{30D1}", query: "\u{30CF}\u{30CF}"))  // パパ is not ハハ
    #expect(!ChatSearch.matches("\u{304C}", query: "\u{304B}"))  // が is not か
  }

  @Test("stroked letters fold to their base letter")
  func strokedLettersFoldToTheirBaseLetter() {
    #expect(ChatSearch.matches("\u{0110}or\u{0111}e", query: "dorde"))
    #expect(ChatSearch.matches("\u{0141}\u{00F3}d\u{017A}", query: "lodz"))
    #expect(ChatSearch.matches("K\u{00F8}benhavn", query: "kobenhavn"))
  }

  @Test("a trailing space in the query is ignored")
  func aTrailingSpaceInTheQueryIsIgnored() {
    #expect(ChatSearch.matches("hello world", query: "hello "))
    #expect(ChatSearch.matchRanges("hello world", query: "hello ") == [0..<5])
  }

  @Test("equal timestamps are listed in the reverse of the screen order")
  func equalTimestampsAreListedInTheReverseOfTheScreenOrder() {
    func message(_ id: String) -> SearchableMessage {
      SearchableMessage(id: id, content: "x", timestamp: 1_000)
    }
    // The screen sorts stably by time and draws newest first, which reads the list backwards
    #expect(
      ChatSearch.findMatchingIds([message("a"), message("b"), message("c")], query: "x")
        == ["c", "b", "a"])
  }

  @Test("the query field does not capitalise what is typed, as Android's field does not")
  func theQueryFieldDoesNotCapitalise() {
    // The type is not Equatable; its description tells one value from another.
    let described = String(describing: ChatSearchHeader.autocapitalization)
    #expect(described == String(describing: TextInputAutocapitalization.never))
    #expect(described != String(describing: TextInputAutocapitalization.sentences))
  }
}
