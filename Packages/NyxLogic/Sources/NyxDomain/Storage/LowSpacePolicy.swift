/// When the phone counts as almost full, and how long a dismissed banner stays away: nyx-android's
/// `LowSpacePolicy`.
public enum LowSpacePolicy {
  private static let oneGiB: Int64 = 1 << 30
  private static let percent: Int64 = 10

  /// The banner stays dismissed for this long: 7 days, in milliseconds.
  public static let dismissForMillis: Int64 = 7 * 24 * 60 * 60 * 1_000

  /// Free space under 10% of the total or under 1 GiB, whichever is smaller. The product wraps, as
  /// Kotlin's `Long` multiplication does.
  public static func isLow(freeBytes: Int64, totalBytes: Int64) -> Bool {
    if totalBytes <= 0 { return false }
    let threshold = min(totalBytes &* percent / 100, oneGiB)
    return freeBytes < threshold
  }

  /// Whether a banner dismissed at `dismissedAt` stays hidden at `now`: from the dismissal until
  /// 7 days after it.
  public static func isDismissed(dismissedAt: Int64?, now: Int64) -> Bool {
    guard let dismissedAt else { return false }
    let elapsed = now &- dismissedAt
    return elapsed >= 0 && elapsed < dismissForMillis
  }
}
