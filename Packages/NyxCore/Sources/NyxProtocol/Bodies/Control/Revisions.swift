/// The revisions that are stamped from a clock: a chat's synced state, the level and name, a profile
/// name or picture. One is taken only up to `maxAhead` past our clock, which leaves room for a device
/// whose clock is far off, and stops a single huge one from outranking every later change.
public enum Revisions {
  /// 366 days, in milliseconds.
  public static let maxAhead: Int64 = 366 * 24 * 60 * 60 * 1_000

  public static func isSound(_ rev: Int64, now: Int64) -> Bool { rev <= now + maxAhead }

  /// `stored` as far as it counts: one stored past the ceiling counts as none, so the next change
  /// replaces it.
  public static func held(_ stored: Int64, now: Int64) -> Int64 {
    isSound(stored, now: now) ? stored : 0
  }
}
