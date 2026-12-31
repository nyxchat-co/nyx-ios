import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// What follows the session: the port of nyx-android's `ScheduledSendCoordinatorTest`, with no
/// alarm. Nothing
/// is read before the session is open, then what came due is sent at once, each later one at its
/// time, and what came due while the app was in the background at each foregrounding. Time is the
/// wall clock the times are read against (`wall`), which a test sets, and the sleeper the waits
/// park on (`sleeper`), which a test advances.
@Suite(.timeLimit(.minutes(1)))
struct RunScheduledSendUseCaseTests {
  private let scheduled = FakeScheduledMessageRepository()
  private let session = FakeSessionOpening()
  private let usable = FakeSessionUsable()
  private let visibility = FakeAppVisibility()
  private let wall = FixedClock(now: 10_000)
  private let sleeper = TestClock()
  private let sink = RecordingLogSink()

  private func start(session: FakeSessionOpening? = nil) -> Task<Void, any Error> {
    let scheduled = scheduled
    let load: @Sendable () throws -> any ScheduledMessageRepository = { scheduled }
    let work = RunScheduledSendUseCase(
      session: session ?? self.session, usable: usable, scheduled: load,
      sendDue: SendDueScheduledMessagesUseCase(
        session: usable, scheduled: load,
        clock: wall, spread: { _ in }),
      visibility: visibility, clock: wall, sleeper: sleeper, log: sink.log(.chat))
    return Task { try await work() }
  }

  private func waiting(_ id: String, at: Int64) -> Message {
    Message(
      id: id, conversationId: "c", senderId: "me", content: id, timestamp: at,
      status: .scheduled, type: .text, scheduledAt: at)
  }

  private var claimed: [String] { scheduled.claims.map(\.messageId) }

  @Test("reads nothing until the session is open, then sends what came due, in order")
  func sendsWhatCameDueAtTheUnlock() async {
    let closed = FakeSessionOpening(open: false)
    scheduled.rows = [waiting("due", at: 1_000), waiting("ahead", at: 50_000)]
    let work = start(session: closed)
    #expect(await waitUntil { closed.waits == 1 })
    #expect(claimed.isEmpty)

    closed.open()

    #expect(await waitUntil { claimed == ["due"] })
    work.cancel()
  }

  @Test("ends at once when the session is not usable")
  func endsLocked() async throws {
    usable.usable = false
    scheduled.rows = [waiting("due", at: 1_000)]

    try await start().value

    #expect(claimed.isEmpty)
  }

  @Test("waits for the time in slices and sends at it, then the next one at its own")
  func sendsAtTheTime() async {
    scheduled.rows = [waiting("first", at: 70_000), waiting("second", at: 100_000)]
    let work = start()

    #expect(await sleeper.waitForSleepers(1))
    // a slice is 30 s: the first wake is not the time
    #expect(sleeper.nextDeadline == .at(.milliseconds(30_000)))
    wall.now += 30_000
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await sleeper.waitForSleepers(1))
    #expect(claimed.isEmpty)

    wall.now = 70_000
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await waitUntil { claimed == ["first"] })

    // the claim moved the time to the second, and the wait follows it
    #expect(await sleeper.waitForSleepers(1))
    wall.now = 100_000
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await waitUntil { claimed == ["first", "second"] })
    work.cancel()
  }

  @Test("waits for the new time when a message is moved to an earlier one")
  func followsAMovedTime() async throws {
    scheduled.rows = [waiting("a", at: 70_000)]
    let work = start()
    #expect(await sleeper.waitForSleepers(1))

    _ = try await scheduled.reschedule("a", at: 15_000)

    #expect(await waitUntil { sleeper.deadlines.contains(.at(.milliseconds(5_000))) })
    wall.now = 15_000
    sleeper.advance(by: .milliseconds(5_000))
    #expect(await waitUntil { claimed == ["a"] })
    work.cancel()
  }

  @Test("sends what came due at each foregrounding, and nothing while locked")
  func sendsOnTheForeground() async {
    let work = start()
    #expect(await waitUntil { visibility.readerCount == 1 })
    scheduled.rows = [waiting("a", at: 1_000)]
    usable.usable = false

    visibility.emitStart()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(claimed.isEmpty)

    usable.usable = true
    visibility.emitStart()
    #expect(await waitUntil { claimed == ["a"] })
    work.cancel()
  }
}
