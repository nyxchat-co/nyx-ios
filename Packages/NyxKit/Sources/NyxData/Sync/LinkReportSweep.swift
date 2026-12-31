import Foundation
import NyxDomain
import NyxFoundation
import os

/// Bound while the work of a mailbox link-up that the sweep dialled runs. Only such a link-up
/// carries a report of this device's keys that is not late: a wake, a send of the person and a
/// redial bring a link up at a time the app did not draw.
public enum SweptLinkUp {
  @TaskLocal public static var active = false
}

/// Bound while the work of a mailbox link-up runs that opening its chat dialled.
public enum OpenedLinkUp {
  @TaskLocal public static var active = false
}

/// When the sweep takes a linked device's link pair for a report that is overdue on it. A report
/// leaves on a link-up the sweep dialled, and a pair that wakes dial again and again would never be
/// due by the time of its last link-up.
public final class LinkReportSweep: Sendable {
  private static let hour: Int64 = 60 * 60 * 1_000
  /// The open-app time a report is overdue before the pair is due for it.
  static let wait: ClosedRange<Int64> = hour...4 * hour
  /// The least each stretch of open app counts towards it.
  static let leastCounted: Duration = .seconds(10 * 60)
  /// How long the app is open at a stretch before the pair is due: this, or after a wait that was
  /// used up in an earlier stretch, a drawn time from `shortFloor`.
  static let floor: Duration = .seconds(10 * 60)
  static let shortFloor: ClosedRange<Int64> = 2 * 60 * 1_000...3 * 60 * 1_000
  /// Two looks further apart than this had a time between them in which the app did not run.
  static let longestLook: Duration = .seconds(3 * 60)
  static let leftKey = "device_report_wait_ms"

  /// One stretch of open app: what a session is on a phone that keeps it while in the background.
  private struct Stretch {
    var age: Duration?
    var open: Duration = .zero
    var counted: Duration?
    var floor: Duration?
  }

  private let overdue: @Sendable () async -> Bool
  private let pair: @Sendable () async -> String?
  private let times: MailboxMoveTimes
  private let draw: @Sendable (ClosedRange<Int64>) -> Int64
  private let stretch = OSAllocatedUnfairLock(initialState: Stretch())

  /// - Parameter overdue: the link pair whose report could go now, and since when it could.
  public init(
    overdue: @escaping @Sendable () async -> (pair: String, since: Int64)?, times: MailboxMoveTimes,
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { Int64.random(in: $0) }
  ) {
    self.overdue = { await overdue() != nil }
    self.pair = { await overdue()?.pair }
    self.times = times
    self.draw = draw
  }

  /// One look of the sweep in a session open for `age`: the link pair when it is due for its report.
  public func due(openFor age: Duration) async -> String? {
    let lived = stretch.withLock { last -> Duration in
      // A younger age is a new session
      let previous = last.age.flatMap { age >= $0 ? $0 : nil }
      let since = age - (previous ?? .zero)
      let ran = since <= Self.longestLook
      if !ran || previous == nil { last = Stretch() }
      let lived = ran ? since : .zero
      last.age = age
      last.open += lived
      return lived
    }
    guard var left = try? times.due(Self.leftKey) else { return nil }
    guard let pair = await pair() else {
      if left != 0 { keep(0) }
      return nil
    }
    if left <= 0 || left > Self.wait.upperBound { left = draw(Self.wait) }
    let usedUpBefore = left == 1
    let (charge, due) = stretch.withLock { stretch -> (Duration, Duration) in
      let floor =
        stretch.floor
        ?? (usedUpBefore ? .milliseconds(draw(Self.shortFloor)) : Self.floor)
      stretch.floor = floor
      let before = stretch.counted.map { max($0, Self.leastCounted) } ?? .zero
      let counted = (stretch.counted ?? .zero) + lived
      stretch.counted = counted
      return (max(counted, Self.leastCounted) - before, stretch.open - floor)
    }
    // Used up is kept as the least there is: 0 is no wait drawn
    left = max(left - charge.wholeMilliseconds, 1)
    keep(left)
    return left == 1 && due >= .zero ? pair : nil
  }

  private func keep(_ left: Int64) {
    do {
      try times.keep(Self.leftKey, left)
    } catch {
      NyxLog(.chat).warning("The wait of a key report was not kept: \(errorTypeName(error))")
    }
  }
}
