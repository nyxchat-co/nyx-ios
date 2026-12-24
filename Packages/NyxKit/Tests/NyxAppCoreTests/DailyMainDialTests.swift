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
  private static let hour: Int64 = 3_600_000
  private static let day = 24 * hour

  private struct World {
    var now = DailyMainDialTests.start
    var end = DailyMainDialTests.start
    var dials: [Int64] = []
    var held: [Int64] = []
    var drops = 0
    var reachable = true
    var maximum = true
    var scans: [Int64] = []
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
      isMaximum: { world.withLock { $0.maximum } },
      isWanted: { draining.withLock { $0 }?() == true },
      settle: {
        let isWanted = draining.withLock { $0 }?() == true
        world.withLock {
          let isUp = $0.dials.count > $0.drops
          if isWanted, !isUp { $0.dials.append($0.now) }
          if !isWanted, isUp { $0.drops += 1 }
        }
      },
      isUp: { within in
        world.withLock {
          if !$0.reachable { $0.now += within.wholeMilliseconds }
          return $0.reachable
        }
      },
      scansEndAt: { world.withLock { $0.scans } },
      now: { world.withLock { $0.now } },
      sleep: { wait in
        if draining.withLock({ $0 })?() != true { await Self.socketLetGo(in: world) }
        let isOpen = world.withLock {
          if $0.dials.count > $0.drops { $0.held.append(wait.wholeMilliseconds) }
          $0.now = min($0.now + wait.wholeMilliseconds, $0.end)
          return $0.now < $0.end
        }
        if !isOpen { throw CancellationError() }
      })
    draining.withLock { $0 = { dial.isDraining } }
    await dial.run()
    await Self.socketLetGo(in: world)
  }

  /// Every connection has been let go: nothing else ends one that only waiting DIDs wanted.
  private static func socketLetGo(in world: OSAllocatedUnfairLock<World>) async {
    for _ in 0..<10_000 where world.withLock({ $0.dials.count > $0.drops }) { await Task.yield() }
    #expect(world.withLock { $0.dials.count == $0.drops })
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
    world.withLock { if late { $0.scans = [$0.now + 3 * Self.day + Self.hour] } }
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

  @Test("a visit too short to connect leaves it due, and one that cuts it short has it again")
  func aShortVisitIsNoConnection() async {
    await open(for: 1_000)
    close(for: 3 * Self.day)
    await open(for: AppConstants.Mailbox.mainDialApartMin.wholeMilliseconds)
    #expect(world.withLock { $0.dials.isEmpty })

    // Longer than the wait before it, shorter than that and the whole hold
    await open(for: 200_000)
    #expect(world.withLock { $0.dials.count } == 1)
    await open(for: 600_000)
    #expect(world.withLock { $0.dials.count } == 1)

    close(for: AppConstants.Mailbox.mainDialRetry.wholeMilliseconds)
    await open(for: 600_000)
    #expect(world.withLock { $0.dials.count } == 2)
  }

  @Test("a scan has a connection in the last hours of its life")
  func connectsBeforeAScanEnds() async {
    let least = AppConstants.Mailbox.mainDialGapMin.wholeMilliseconds
    for _ in 0..<20 {
      let end = world.withLock { world in
        let end = world.now + 5 * Self.day
        world.scans = [end]
        return end
      }
      await open(for: 5 * Self.day)
      #expect(world.withLock { $0.dials.contains { $0 > end - least - Self.hour && $0 <= end } })
    }
    let dials = world.withLock { $0.dials }
    #expect(zip(dials.dropFirst(), dials).allSatisfy { $0 - $1 >= least })
  }

  @Test("below Maximum the file keeps no time")
  func keepsNoTimeBelowMaximum() async {
    await open(for: 1_000)
    #expect(WakeTagStore(directory: directory).read().mainDialAt != nil)

    world.withLock { $0.maximum = false }
    await open(for: 1_000)
    #expect(WakeTagStore(directory: directory).read().mainDialAt == nil)
  }
}
