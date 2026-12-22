import Testing

@testable import NyxDomain

/// `ReactionFrecency`: what the quick-reaction bar shows for a history of uses.
struct ReactionFrecencyTests {
  private static let day: Int64 = 24 * 60 * 60 * 1000
  private static let now: Int64 = 100 * day

  private static func use(_ emoji: String, _ score: Double, daysAgo: Int64 = 0) -> ReactionUsage {
    ReactionUsage(emoji: emoji, score: score, updatedAtMs: now - daysAgo * day)
  }

  private static let cases: [(String, [ReactionUsage], [String])] = [
    ("no history gives the defaults", [], ["👍", "❤️", "😂", "😮", "😢", "🙏"]),
    (
      "history first, then defaults in order, no duplicates",
      [use("🔥", 5), use("👍", 2)], ["🔥", "👍", "❤️", "😂", "😮", "😢"]
    ),
    (
      "an old heavy use decays under a fresh light one",
      [use("🎉", 8, daysAgo: 42), use("🥳", 2)], ["🥳", "🎉", "👍", "❤️", "😂", "😮"]
    ),
    (
      "a tie goes to the more recent use",
      [use("🔥", 6, daysAgo: 14), use("🎉", 3)], ["🎉", "🔥", "👍", "❤️", "😂", "😮"]
    ),
    (
      "more than six used emoji keep the top six",
      ["🅰", "🅱", "🆎", "🆑", "🆒", "🆓", "🆔"].enumerated().map { use($1, Double(10 - $0)) },
      ["🅰", "🅱", "🆎", "🆑", "🆒", "🆓"]
    ),
  ]

  @Test(arguments: cases)
  func barRanksByDecayedScoreAndFillsWithDefaults(
    _ name: String, _ usage: [ReactionUsage], _ expected: [String]
  ) {
    #expect(
      ReactionFrecency.bar(usage: usage, nowMs: Self.now) == expected, Comment(rawValue: name))
  }

  @Test func recordingAddsOneAfterDecayingTheEarlierScore() {
    let after = ReactionFrecency.recording(
      "🔥", in: [Self.use("🔥", 4, daysAgo: 14)], nowMs: Self.now)
    #expect(after == [ReactionUsage(emoji: "🔥", score: 3, updatedAtMs: Self.now)])
  }

  @Test func recordingKeepsAtMostFiftyEntries() {
    var usage: [ReactionUsage] = []
    for index in 0..<60 {
      usage = ReactionFrecency.recording(
        String(UnicodeScalar(0x1F600 + index)!), in: usage, nowMs: Self.now + Int64(index))
    }
    #expect(usage.count == ReactionFrecency.maxEntries)
  }
}
