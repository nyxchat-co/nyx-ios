import Foundation
import NyxFoundation
import NyxWake
import Testing
import os

@testable import NyxAppCore

/// The daily main connection against a clock that moves only by what is slept, on a phone where a
/// DID only waits: the socket is wanted while the connection drains and never otherwise.
@Suite(.timeLimit(.minutes(1)))
struct DailyMainDialTests {
  private static let start: Int64 = 1_700_000_000_000
  private static let day: Int64 = 86_400_000

  private struct World {
    var now = DailyMainDialTests.start
    var end = DailyMainDialTests.start
    var dials: [Int64] = []
    var held: [Int64] = []
    var reachable = true
    var late = false
  }

  private let world = OSAllocatedUnfairLock(initialState: World())
  private let directory = FileManager.default.temporaryDirectory.appending(
    path: UUID().uuidString, directoryHint: .isDirectory)

  /// One session of the app, open for `length` milliseconds, over the file the last one left.
  private func open(for length: Int64) async {
    let world = world
    world.withLock { $0.end = $0.now + length }
    let draining = OSAllocatedUnfairLock<(@Sendable () -> Bool)?>(initialState: nil)
    let dial = DailyMainDial(
      store: WakeTagStore(directory: directory, now: { world.withLock { $0.now } }),
      isMaximum: { true },
      isWanted: { draining.withLock { $0 }?() == true },
      settle: {
        guard draining.withLock({ $0 })?() == true else { return }
        world.withLock { $0.dials.append($0.now) }
      },
      isUp: { within in
        world.withLock {
          if !$0.reachable { $0.now += within.wholeMilliseconds }
          return $0.reachable
        }
      },
      isLate: { world.withLock { $0.late } },
      now: { world.withLock { $0.now } },
      sleep: { wait in
        let isOpen = world.withLock {
          if $0.dials.count > $0.held.count { $0.held.append(wait.wholeMilliseconds) }
          $0.now = min($0.now + wait.wholeMilliseconds, $0.end)
          return $0.now < $0.end
        }
        if !isOpen { throw CancellationError() }
      })
    draining.withLock { $0 = { dial.isDraining } }
    await dial.run()
  }

  private func close(for length: Int64) { world.withLock { $0.now += length } }

  @Test("what only waits gets one connection a day at a random time, long enough to drain")
  func onceADay() async {
    await open(for: 10 * Self.day)

    let (dials, held) = world.withLock { ($0.dials, $0.held) }
    #expect((6...19).contains(dials.count))
    #expect(held.allSatisfy { $0 > AppConstants.Invite.drainSettle.wholeMilliseconds })
    let gaps = zip(dials.dropFirst(), dials).map { $0 - $1 }
    #expect(gaps.allSatisfy { $0 >= AppConstants.Mailbox.mainDialGapMin.wholeMilliseconds })
    #expect(Set(gaps).count == gaps.count)
  }

  @Test(
    "an overdue connection is made once, apart from the opening and sooner for a scan near its end",
    arguments: [
      (false, AppConstants.Mailbox.mainDialApartMax),
      (true, AppConstants.Mailbox.mainDialApartLate),
    ])
  func overdueOnce(late: Bool, most: Duration) async throws {
    world.withLock { $0.late = late }
    await open(for: 1_000)
    close(for: 3 * Self.day)
    let opened = world.withLock { $0.now }

    for _ in 0..<20 { await open(for: 600_000) }

    let dials = world.withLock { $0.dials }
    #expect(dials.count == 1)
    let apart = try #require(dials.first) - opened
    #expect(apart >= AppConstants.Mailbox.mainDialApartMin.wholeMilliseconds)
    #expect(apart <= most.wholeMilliseconds)
  }

  @Test("a connection that did not come up is tried again after an hour, not at the next start")
  func retriesAfterAnHour() async {
    world.withLock { $0.reachable = false }
    await open(for: 1_000)
    close(for: 3 * Self.day)
    await open(for: 1_200_000)
    #expect(world.withLock { $0.dials.count } == 1)

    await open(for: 1_200_000)
    #expect(world.withLock { $0.dials.count } == 1)

    close(for: AppConstants.Mailbox.mainDialRetry.wholeMilliseconds)
    await open(for: 1_200_000)
    #expect(world.withLock { $0.dials.count } == 2)
  }
}
