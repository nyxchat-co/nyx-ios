import Foundation
import NyxDomain
import NyxFoundation
import os

/// Bound while the work of a mailbox link-up that the sweep dialled runs. Only such a link-up
/// carries a report of this device's keys, or its first write from a new mailbox: a wake, a send of
/// the person and a redial bring a link up at a time the app did not draw.
public enum SweptLinkUp {
  @TaskLocal public static var active = false
}

/// When the sweep takes a linked device's link pair for a report that is overdue on it. A report
/// only leaves on a link-up the sweep dialled, and a pair that wakes dial again and again would
/// never be due by the time of its last link-up.
public final class LinkReportSweep: Sendable {
  private static let hour: Int64 = 60 * 60 * 1_000
  /// The open-app time a report is overdue before the pair is due for it.
  static let wait: ClosedRange<Int64> = hour...4 * hour
  /// How long the app is open at a stretch before the pair is due for an overdue report.
  static let sessionAge: Duration = .seconds(10 * 60)
  /// After this long no session was long enough: the pair is due at the sweep's ordinary turn.
  static let longestOverdue = 3 * 24 * hour
  /// Two looks further apart than this had a time between them in which the app did not run.
  static let longestLook: Duration = .seconds(3 * 60)
  static let leftKey = "device_report_wait_ms"

  private let overdue: @Sendable () async -> (pair: String, since: Int64)?
  private let times: MailboxMoveTimes
  private let now: @Sendable () -> Int64
  private let draw: @Sendable (ClosedRange<Int64>) -> Int64
  /// The session's age at the last look, and how long the app had then been open at a stretch.
  private let look = OSAllocatedUnfairLock<(age: Duration?, open: Duration)>(
    initialState: (nil, .zero))

  /// - Parameter overdue: the link pair whose report could go now, and since when it could.
  public init(
    overdue: @escaping @Sendable () async -> (pair: String, since: Int64)?, times: MailboxMoveTimes,
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis },
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { Int64.random(in: $0) }
  ) {
    self.overdue = overdue
    self.times = times
    self.now = now
    self.draw = draw
  }

  /// One look of the sweep in a session open for `age`: the link pair when it is due for its report.
  public func due(openFor age: Duration) async -> String? {
    let (lived, open) = look.withLock { last -> (Duration, Duration) in
      // A younger age is a new session
      let previous = last.age.flatMap { age >= $0 ? $0 : nil }
      let since = age - (previous ?? .zero)
      let ran = since <= Self.longestLook
      last = (age, ran ? (previous == nil ? since : last.open + since) : .zero)
      return (ran ? since : .zero, last.open)
    }
    guard var left = try? times.due(Self.leftKey) else { return nil }
    guard let report = await overdue() else {
      if left != 0 { keep(0) }
      return nil
    }
    if left <= 0 || left > Self.wait.upperBound { left = draw(Self.wait) }
    // Used up is kept as the least there is: 0 is no wait drawn
    left = max(left - lived.wholeMilliseconds, 1)
    keep(left)
    if now() - report.since > Self.longestOverdue { return report.pair }
    return left == 1 && open >= Self.sessionAge ? report.pair : nil
  }

  private func keep(_ left: Int64) {
    do {
      try times.keep(Self.leftKey, left)
    } catch {
      NyxLog(.chat).warning("The wait of a key report was not kept: \(errorTypeName(error))")
    }
  }
}
