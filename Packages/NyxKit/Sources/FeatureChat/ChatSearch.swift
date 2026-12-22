import Foundation
import NyxDomain

/// Matching for in-conversation search, kept apart from the view model so the bubbles can
/// highlight with exactly the rule that found the message.
/// The rule itself is `SearchText`'s.
enum ChatSearch {
  static func matches(_ text: String, query: String) -> Bool {
    SearchText.matches(text, query: query)
  }

  static func matchRanges(_ text: String, query: String) -> [Range<Int>] {
    SearchText.matchRanges(text, query: query)
  }

  /// The ids of the messages whose text matches `query`, newest first, over the stored text of a
  /// whole conversation so that a search reaches past the messages the screen holds. A caption
  /// counts as text: it is stored in `content`. The caller leaves system notices out. Ties on the
  /// timestamp keep the screen's order, which is a stable sort read backwards.
  static func findMatchingIds(_ messages: [SearchableMessage], query: String) -> [String] {
    let matches = SearchText.matcher(for: query)
    let matching = messages.enumerated().filter { _, message in matches(message.content) }
    // A stable sort by time: equal timestamps keep their order, as Kotlin's `sortedBy` does
    return
      matching
      .sorted { lhs, rhs in
        lhs.element.timestamp != rhs.element.timestamp
          ? lhs.element.timestamp < rhs.element.timestamp : lhs.offset < rhs.offset
      }
      .reversed()
      .map(\.element.id)
  }
}
