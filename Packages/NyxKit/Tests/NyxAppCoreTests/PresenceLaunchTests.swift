import Foundation
import NyxDomain
import Testing
import os

@testable import NyxAppCore

/// What happens to the presence check at a launch and at a wake-up: an overdue state erases before
/// the app starts, whatever the erase returns the app starts, and a wake-up task is told it ended
/// only when the erase has.
@MainActor
struct PresenceLaunchTests {
  private final class Events: Sendable {
    private let list = OSAllocatedUnfairLock<[String]>(initialState: [])
    func record(_ event: String) { list.withLock { $0.append(event) } }
    var all: [String] { list.withLock { $0 } }
  }

  private final class Store: PresenceStateStore {
    let box: OSAllocatedUnfairLock<PresenceState?>
    init(_ state: PresenceState?) { box = OSAllocatedUnfairLock(initialState: state) }
    func current() -> PresenceState? { box.withLock { $0 } }
    func save(_ state: PresenceState) -> Bool {
      box.withLock { $0 = state }
      return true
    }
    func delete() -> Bool {
      box.withLock { $0 = nil }
      return true
    }
  }

  private struct Clock: PresenceClock {
    func now() -> PresenceNow {
      PresenceNow(elapsedMs: 1_000 + 8 * 86_400_000, boot: "1", wallMs: 5_000_000)
    }
  }

  private struct Scheduler: PresenceScheduler {
    func apply(_ plan: PresencePlan) {}
    func cancel() {}
  }

  private struct Vault: VaultDestroyer {
    let events: Events
    func destroy() async { events.record("vault") }
  }

  private struct Duress: DuressResponse {
    let events: Events
    let completes: Bool
    func run() async -> Bool {
      events.record("erase")
      return completes
    }
  }

  private struct Session: SessionLocking {
    func onLocked() -> Bool { false }
    func awaitLockClose() async {}
  }

  private let events = Events()

  /// A state counting since a boot 8 days before `Clock`'s moment, on a 7-day interval: overdue.
  private func check(overdue: Bool, completes: Bool = true) -> PresenceCheck {
    let state = PresenceState(
      enabled: true, intervalMs: PresenceInterval.days7.millis, usedMs: overdue ? 0 : 1,
      anchorElapsedMs: overdue ? 1_000 : 1_000 + 8 * 86_400_000 - 5_000, anchorBoot: "1",
      anchorWallMs: 5_000_000, remindedStage: 0)
    let events = events
    return PresenceCheck(
      store: Store(state), clock: Clock(), scheduler: Scheduler(),
      vault: { Vault(events: events) }, duress: { Duress(events: events, completes: completes) },
      sessionLock: { Session() })
  }

  @Test("a launch with an overdue state erases before the process starts")
  func overdueLaunchErasesFirst() async {
    let events = events

    let waiting = NyxAppDelegate.start(after: check(overdue: true)) { events.record("start") }
    await waiting?.value

    #expect(waiting != nil)
    #expect(events.all == ["vault", "erase", "start"])
  }

  @Test("the process starts after an erase that could not finish, so the next look retries")
  func startsAfterAFailedErase() async {
    let events = events

    await NyxAppDelegate.start(after: check(overdue: true, completes: false)) {
      events.record("start")
    }?.value

    #expect(events.all == ["vault", "erase", "start"])
  }

  @Test("a launch with nothing due starts at once and erases nothing")
  func clearLaunchStartsAtOnce() {
    let events = events

    let waiting = NyxAppDelegate.start(after: check(overdue: false)) { events.record("start") }

    #expect(waiting == nil)
    #expect(events.all == ["start"])
  }

  @Test("the wake-up task ends after the erase and says it succeeded")
  func workerEndsAfterTheErase() async {
    let events = events
    let worker = PresenceWorker(check: check(overdue: true))

    let ended = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    await worker.run { success in
      events.record("completed")
      ended.withLock { $0 = success }
    }.value

    #expect(events.all == ["vault", "erase", "completed"])
    #expect(ended.withLock { $0 } == true)
  }

  @Test("the wake-up task of a check that is not due ends at once with nothing erased")
  func workerEndsWhenNothingIsDue() async {
    let events = events
    let worker = PresenceWorker(check: check(overdue: false))

    await worker.run { _ in events.record("completed") }.value

    #expect(events.all == ["completed"])
  }

  private struct LockResult: SessionLocking {
    let locked: Bool
    func onLocked() -> Bool { locked }
    func awaitLockClose() async {}
  }

  @Test(
    "the presence check's lock goes on to the login screen when a session was locked, and only then"
  )
  func lockNavigatesToLogin() {
    let events = events
    let navigates = { @Sendable in events.record("login") }

    #expect(
      PresenceSessionLock(session: LockResult(locked: true), navigateToLogin: navigates).onLocked())
    #expect(
      !PresenceSessionLock(session: LockResult(locked: false), navigateToLogin: navigates)
        .onLocked())

    #expect(events.all == ["login"])
  }
}
