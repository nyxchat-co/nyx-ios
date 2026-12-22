import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// The day's count of automatic downloads per sender DID (`docs/protocols/attachments.md`, "On the
/// device": at most 50, "The app helps"), kept in `AutoDownloadPreferences`, so a process the
/// system kills and starts again lets no more through on the same day. The day is the UTC day by
/// the device clock.
///
/// No DID is stored. Each is kept as base64url of its HMAC-SHA256 under a random key of the day,
/// truncated to `tagBytes` bytes, and the day's key and counts are replaced, not added to, when the
/// day changes: only today's counts are kept, and nothing links one day's senders to another's.
///
/// The stored value is `1|<day>|<key>|<tag>=<count>,…`, read and written as Android reads and
/// writes it: split at each `|`, `,` and `=` code unit, the numbers read by `Long.parseLong` and
/// `Integer.parseInt`, the key by the JDK's lenient base64url decoder.
public final class AutoDownloadCounts: Sendable {
  private static let key = "auto_download_counts"
  private static let version = "1"
  private static let field: UInt16 = 0x7C  // |
  private static let entry: UInt16 = 0x2C  // ,
  private static let count: UInt16 = 0x3D  // =
  private static let keyBytes = 32
  private static let tagBytes = 16
  private static let dayMs: Int64 = 86_400_000

  private let preferences: any AutoDownloadPreferences
  private let clock: @Sendable () -> Int64
  private let random: @Sendable () -> Data
  /// One take at a time, across the read and the write.
  private let lock = AsyncLock()

  /// The counts in `preferences`, by the wall clock, with day keys from the system's secure
  /// random generator.
  public convenience init(preferences: any AutoDownloadPreferences, clock: any NyxClock) {
    self.init(
      preferences: preferences, clock: { clock.currentTimeMillis },
      random: { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } })
  }

  /// The counts with `clock`, milliseconds since 1970, and `random`, which gives a day's 32-byte
  /// key.
  init(
    preferences: any AutoDownloadPreferences, clock: @escaping @Sendable () -> Int64,
    random: @escaping @Sendable () -> Data
  ) {
    self.preferences = preferences
    self.clock = clock
    self.random = random
  }

  /// Counts one automatic download of `senderDid` today; false, counting nothing, once it reached
  /// `cap` today.
  ///
  /// - Throws: what the preferences throw; `CancellationError` when cancelled while it waits for
  ///   another take.
  public func take(_ senderDid: String, cap: Int) async throws -> Bool {
    try await lock.withLock {
      let today = Self.floorDiv(clock(), Self.dayMs)
      var day: Day
      if let stored = try load(), stored.day == today {
        day = stored
      } else {
        day = Day(day: today, key: random(), counts: [])
      }
      let tag = day.tagOf(senderDid)
      let current = day.count(of: tag)
      if current >= cap { return false }
      day.set(tag, current + 1)
      try preferences.putString(Self.key, day.encode())
      return true
    }
  }

  /// The stored day, or nil when there is none or it does not read as one.
  private func load() throws -> Day? {
    guard let stored = try preferences.getString(Self.key) else { return nil }
    let parts = Self.split(stored, Self.field)
    guard parts.count == 4, KotlinText.equals(parts[0], Self.version) else { return nil }
    var day = Day(day: 0, key: Data(), counts: [])
    if !parts[3].isEmpty {
      for entry in Self.split(parts[3], Self.entry) {
        let pair = Self.split(entry, Self.count)
        // A number or a key that does not read: start the day again
        guard pair.count == 2, let count = AndroidText.parseInt(pair[1]) else { return nil }
        day.set(pair[0], Int(count))
      }
    }
    guard let number = AndroidText.parseLong(parts[1]),
      let key = Base64Url.decodeLeniently(parts[2]), key.count == Self.keyBytes
    else { return nil }
    day.day = number
    day.key = key
    return day
  }

  /// Kotlin's `split(separator)` at one code unit: every piece, the empty ones included.
  private static func split(_ text: String, _ separator: UInt16) -> [String] {
    text.utf16.split(separator: separator, omittingEmptySubsequences: false).map {
      String(decoding: $0, as: UTF16.self)
    }
  }

  /// `Math.floorDiv`.
  private static func floorDiv(_ value: Int64, _ divisor: Int64) -> Int64 {
    let quotient = value / divisor
    return (value % divisor != 0 && (value < 0) != (divisor < 0)) ? quotient - 1 : quotient
  }

  /// One day's key and counts, the counts in the order they were first stored, as Kotlin's
  /// `LinkedHashMap` keeps them; tags are matched code unit for code unit.
  private struct Day {
    var day: Int64
    var key: Data
    var counts: [(tag: String, count: Int)]

    func count(of tag: String) -> Int {
      counts.first { KotlinText.equals($0.tag, tag) }?.count ?? 0
    }

    /// `counts[tag] = count`: a tag already there keeps its place.
    mutating func set(_ tag: String, _ count: Int) {
      if let index = counts.firstIndex(where: { KotlinText.equals($0.tag, tag) }) {
        counts[index].count = count
      } else {
        counts.append((tag, count))
      }
    }

    func tagOf(_ senderDid: String) -> String {
      let mac = HMAC<SHA256>.authenticationCode(
        for: Data(senderDid.utf8), using: SymmetricKey(data: key))
      return Base64Url.encode(Data(mac).prefix(AutoDownloadCounts.tagBytes))
    }

    func encode() -> String {
      [
        AutoDownloadCounts.version,
        String(day),
        Base64Url.encode(key),
        counts.map { "\($0.tag)=\($0.count)" }.joined(separator: ","),
      ].joined(separator: "|")
    }
  }
}
