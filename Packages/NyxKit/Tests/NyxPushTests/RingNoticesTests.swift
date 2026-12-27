import Foundation
import NyxDomain
import NyxFoundation
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxPush

/// What the screen shows of the wakes around a push's ring, during it and once it is over.
@Suite(.timeLimit(.minutes(1)))
struct RingNoticesTests {
  enum Event: Sendable {
    /// A wake alert of these kinds, some of which waited on screen before it.
    case wake([NotificationKind], older: Set<NotificationKind> = [])
    case missedCall
    case ring(until: Double)
    case open
  }

  /// Seconds from the start of the ring, which lasts `rings` seconds.
  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var events: [(at: Double, event: Event)]
    var rings = 10.0
    /// The steps of the drained queue, by the seconds from the start of the ring.
    var steps: @Sendable (Double) -> Int? = { _ in 1 }
    var isAllRead = false
    /// On screen half a second before the ring ends, and at the end.
    var during: [String] = []
    let after: [String]
  }

  static let rows = [
    Row(
      testDescription: "a wake 2 s before the ring, then the app is opened",
      events: [(-2, .wake([.chat])), (9.8, .open)], after: []),
    Row(
      testDescription: "a wake 20 s before the ring",
      events: [(-20, .wake([.chat]))], during: ["wake CHAT"], after: ["wake CHAT"]),
    Row(
      testDescription: "a wake that took over one from long before",
      events: [(-2, .wake([.chat], older: [.chat]))], during: ["wake CHAT"],
      after: ["wake CHAT"]),
    Row(
      testDescription: "a wake before the ring, which is missed",
      events: [(-2, .wake([.chat])), (40.5, .missedCall)], rings: 40, after: ["MISSED_CALL"]),
    Row(
      testDescription: "wakes 5 s and 20 s into the ring, which is cancelled with a notice",
      events: [(5, .wake([.chat])), (20, .wake([.message])), (30.5, .wake([.missedCall]))],
      rings: 30, after: ["wake MISSED_CALL"]),
    Row(
      testDescription: "a wake into the ring, which is declined",
      events: [(5, .wake([.chat]))], after: ["quiet CHAT"]),
    Row(
      testDescription: "a wake that cannot be read, and a declined ring",
      events: [(5, .wake([.message]))], after: ["quiet MESSAGE"]),
    Row(
      testDescription: "a ring cancelled with no notice of a missed call",
      events: [(-2, .wake([.chat])), (10.5, .wake([.callEnded]))],
      after: ["wake CALL_ENDED", "quiet CHAT"]),
    Row(
      testDescription: "a missed call from before the ring is no notice of it",
      events: [(-60, .missedCall), (-2, .wake([.chat]))], during: ["MISSED_CALL"],
      after: ["MISSED_CALL", "quiet CHAT"]),
    Row(
      testDescription: "a session that is open and has nothing unread",
      events: [(-2, .wake([.chat]))], isAllRead: true, after: []),
    Row(
      testDescription: "nothing unread, but the queue moved after the ring",
      events: [(-2, .wake([.chat]))], steps: { $0 < 12 ? 1 : 2 }, isAllRead: true,
      after: ["quiet CHAT"]),
    Row(
      testDescription: "nothing unread, and no connection",
      events: [(-2, .wake([.chat]))], steps: { _ in nil }, isAllRead: true,
      after: ["quiet CHAT"]),
    Row(
      testDescription: "a second ring right after the first, declined too",
      events: [(-2, .wake([.chat])), (11, .ring(until: 20)), (15, .wake([.chat]))],
      after: ["quiet CHAT"]),
    Row(
      testDescription: "an alert that shows more than New message",
      events: [(-2, .wake([.chat, .connection])), (5, .wake([.whistle]))],
      during: ["wake CHAT+CONNECTION", "wake WHISTLE"],
      after: ["wake CHAT+CONNECTION", "wake WHISTLE"]),
  ]

  private struct Script {
    var seconds = 0.0
    var pending: [(at: Double, event: Event)] = []
    var ringsUntil = 0.0
    var isOpen = false
    var during: [String]?
  }

  private let center = FakeUserNotificationCenter()
  private let script = OSAllocatedUnfairLock(uncheckedState: Script())
  private static let start = Date(timeIntervalSince1970: 1_700_000_000)

  @Test(
    "New message is off the screen while a push rings, and back unless it is accounted for",
    arguments: rows)
  func screen(_ row: Row) async {
    script.withLockUnchecked {
      $0.pending = row.events
      $0.ringsUntil = row.rings
    }
    advance(to: 0, rings: row.rings)
    let notifier = SystemIncomingNotifier(
      center: center, pushState: nil, texts: WakeTexts(), isInForeground: { false },
      clock: ManualClock(wallMillis: 0), log: RecordingLogSink().log(.push))
    let notices = RingNotices(
      center: center, notifier: notifier,
      ports: RingNotices.Ports(
        isRinging: { script.withLockUnchecked { $0.seconds < $0.ringsUntil && $0.seconds >= 0 } },
        isOpened: { script.withLockUnchecked { $0.isOpen } },
        queueSteps: { row.steps(script.withLockUnchecked { $0.seconds }) },
        isAllRead: { row.isAllRead }, inBackgroundTime: { await $0() },
        now: { Self.start.addingTimeInterval(script.withLockUnchecked { $0.seconds }) },
        sleep: { duration in
          let seconds = script.withLockUnchecked { $0.seconds }
          advance(to: seconds + Double(duration.wholeMilliseconds) / 1_000, rings: row.rings)
        }))

    await notices.ringStarted()

    #expect(script.withLockUnchecked { $0.during } == row.during)
    #expect(onScreen == row.after)
    #expect(center.added.allSatisfy { !$0.alerts })
  }

  @Test("a ring that ends between two looks at it still owes its notice")
  func endsBetweenTwoLooks() async {
    let looks = OSAllocatedUnfairLock(initialState: 0)
    center.now = Self.start
    center.deliverWakeAlert(.kinds([.chat]), identifier: "wake")
    let notifier = SystemIncomingNotifier(
      center: center, pushState: nil, texts: WakeTexts(), isInForeground: { false },
      clock: ManualClock(wallMillis: 0), log: RecordingLogSink().log(.push))
    let notices = RingNotices(
      center: center, notifier: notifier,
      ports: RingNotices.Ports(
        isRinging: {
          looks.withLock {
            $0 += 1
            return $0 <= 2
          }
        }, isOpened: { false }, queueSteps: { nil }, isAllRead: { false },
        inBackgroundTime: { await $0() },
        now: { Self.start }, sleep: { _ in }))

    await notices.ringStarted()

    #expect(onScreen == ["quiet CHAT"])
  }

  /// Moves the time on and lets what is due by then happen.
  private func advance(to seconds: Double, rings: Double) {
    let due = script.withLockUnchecked { script in
      script.seconds = seconds
      defer { script.pending.removeAll { $0.at <= seconds } }
      return script.pending.filter { $0.at <= seconds }
    }
    for (at, event) in due {
      center.now = Self.start.addingTimeInterval(at)
      switch event {
      case .wake(let kinds, let older):
        center.deliverWakeAlert(.kinds(kinds), identifier: "wake \(at)", olderKinds: older)
      case .missedCall:
        center.deliverWakeAlert(
          .asSent, identifier: SystemIncomingNotifier.identifier(for: .missedCall))
      case .ring(let until): script.withLockUnchecked { $0.ringsUntil = until }
      case .open: script.withLockUnchecked { $0.isOpen = true }
      }
    }
    if seconds >= rings - 0.5 {
      let shown = onScreen
      script.withLockUnchecked { if $0.during == nil { $0.during = shown } }
    }
  }

  private var onScreen: [String] {
    center.onScreen.map { shown in
      if let local = shown.local { return "quiet \(local.kind.rawValue)" }
      guard case .kinds(let kinds, _) = shown.wakeAlert else { return "MISSED_CALL" }
      return "wake " + kinds.map(\.rawValue).joined(separator: "+")
    }
  }
}
