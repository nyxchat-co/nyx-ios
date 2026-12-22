import Foundation

/// How much one emoji has been used as a reaction: `score` as of `updatedAtMs`.
public struct ReactionUsage: Codable, Equatable, Sendable {
  public let emoji: String
  public let score: Double
  public let updatedAtMs: Int64

  public init(emoji: String, score: Double, updatedAtMs: Int64) {
    self.emoji = emoji
    self.score = score
    self.updatedAtMs = updatedAtMs
  }
}

/// Where the usage of reaction emoji is kept, on this device only.
public protocol ReactionUsageStore: Sendable {
  func load() throws -> [ReactionUsage]
  func save(_ usage: [ReactionUsage]) throws
}

/// Ranks the emoji a person reacts with by how often and how recently: each use adds 1 to the
/// emoji's score, and every score halves every 14 days.
public enum ReactionFrecency {
  public static let halfLifeMs: Double = 14 * 24 * 60 * 60 * 1000
  public static let maxEntries = 50
  public static let pickerRecentSize = 24
  public static let barSize = ReactionRules.quickEmoji.count

  /// `usage` after one more use of `emoji` at `nowMs`, at most `maxEntries` long.
  public static func recording(
    _ emoji: String, in usage: [ReactionUsage], nowMs: Int64
  ) -> [ReactionUsage] {
    var kept = usage.filter { !$0.emoji.isSameText(as: emoji) }
    let earlier = usage.first { $0.emoji.isSameText(as: emoji) }
    let score = (earlier.map { decayed($0, at: nowMs) } ?? 0) + 1
    kept.append(ReactionUsage(emoji: emoji, score: score, updatedAtMs: nowMs))
    return Array(ranked(kept, at: nowMs).prefix(maxEntries))
  }

  /// The emoji of `usage`, most used first.
  public static func ranking(_ usage: [ReactionUsage], nowMs: Int64) -> [String] {
    ranked(usage, at: nowMs).map(\.emoji)
  }

  /// The emoji of the picker's recent section: the `pickerRecentSize` most used.
  public static func pickerRecent(_ usage: [ReactionUsage], nowMs: Int64) -> [String] {
    Array(ranking(usage, nowMs: nowMs).prefix(pickerRecentSize))
  }

  /// The quick-reaction bar: the most used emoji, then the defaults of `ReactionRules.quickEmoji`
  /// in their order for the slots the history leaves, with no emoji twice.
  public static func bar(usage: [ReactionUsage], nowMs: Int64) -> [String] {
    var bar: [String] = []
    for emoji in ranking(usage, nowMs: nowMs) + ReactionRules.quickEmoji
    where !bar.contains(where: { $0.isSameText(as: emoji) }) {
      bar.append(emoji)
      if bar.count == barSize { break }
    }
    return bar
  }

  private static func ranked(_ usage: [ReactionUsage], at nowMs: Int64) -> [ReactionUsage] {
    usage.sorted {
      let (first, second) = (decayed($0, at: nowMs), decayed($1, at: nowMs))
      return first != second ? first > second : $0.updatedAtMs > $1.updatedAtMs
    }
  }

  private static func decayed(_ usage: ReactionUsage, at nowMs: Int64) -> Double {
    let elapsed = Double(max(0, nowMs - usage.updatedAtMs))
    return usage.score * pow(0.5, elapsed / halfLifeMs)
  }
}
