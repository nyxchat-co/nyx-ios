import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// The expiry runner: nyx-android's `RunMessageExpiryUseCaseTest`. Time is two things here: the
/// wall clock the deadlines are read against (`wall`), which a test sets, and the sleeper the
/// waits park on (`sleeper`), which a test advances.
@Suite(.timeLimit(.minutes(1)))
struct RunMessageExpiryUseCaseTests {
  private let lifetime = FakeMessageLifetimeRepository()
  private let session = FakeSessionOpening()
  private let usable = FakeSessionUsable()
  private let visibility = FakeAppVisibility()
  private let wall = FixedClock(now: 1_000_000)
  private let sleeper = TestClock()
  private let sink = RecordingLogSink()

  private var useCase: RunMessageExpiryUseCase {
    RunMessageExpiryUseCase(
      session: session, usable: usable, lifetimes: { [lifetime] in lifetime },
      visibility: visibility, clock: wall, sleeper: sleeper, log: sink.log(.persistence))
  }

  private func start() -> Task<Void, any Error> {
    let work = useCase
    return Task { try await work() }
  }

  private var expireCount: Int { lifetime.calls.filter { $0 == .expireDue }.count }
  private var consumeCount: Int { lifetime.calls.filter { $0 == .consumeViewOnceBacklog }.count }

  @Test("does nothing until the session is open")
  func waitsForTheSession() async {
    let closed = FakeSessionOpening(open: false)
    lifetime.nextExpiry.set(wall.now - 1)
    let work = Task { [lifetime, usable, visibility, wall, sleeper, sink] in
      try await RunMessageExpiryUseCase(
        session: closed, usable: usable, lifetimes: { lifetime }, visibility: visibility,
        clock: wall, sleeper: sleeper, log: sink.log(.persistence))()
    }
    #expect(await waitUntil { closed.waits == 1 })

    #expect(lifetime.calls.isEmpty)
    closed.open()
    #expect(await waitUntil { expireCount == 1 })
    work.cancel()
  }

  @Test("starts the missing clocks once, ahead of the first sweep, and sweeps when that fails")
  func startsMissingClocksFirst() async {
    struct Boom: Error {}
    lifetime.stub { $0.startMissingClocks = { throw Boom() } }
    lifetime.nextExpiry.set(wall.now - 1)
    let work = start()

    #expect(await waitUntil { expireCount == 1 })
    #expect(
      lifetime.calls.filter { $0 != .consumeViewOnceBacklog }
        == [.startMissingClocks, .expireDue])
    work.cancel()
  }

  @Test("ends at once when the session is not usable")
  func endsWithoutAUsableSession() async throws {
    usable.usable = false
    lifetime.nextExpiry.set(wall.now - 1)

    try await start().value

    #expect(lifetime.calls.isEmpty)
  }

  @Test("sweeps at once for a deadline that has passed")
  func sweepsAPastDeadline() async {
    lifetime.nextExpiry.set(wall.now - 5_000)
    let work = start()

    #expect(await waitUntil { expireCount >= 1 })
    work.cancel()
  }

  @Test("waits for a deadline to come, in slices, and sweeps when it does")
  func waitsForTheDeadline() async {
    let due = wall.now + 90_000
    lifetime.nextExpiry.set(due)
    let work = start()

    #expect(await sleeper.waitForSleepers(1))
    // a slice is 30 s: the first wake is not the deadline
    #expect(sleeper.nextDeadline == .at(.milliseconds(30_000)))
    wall.now += 30_000
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await sleeper.waitForSleepers(1))
    #expect(expireCount == 0)

    wall.now = due
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await waitUntil { expireCount == 1 })
    work.cancel()
  }

  @Test("sweeps again, after 30 s, while a transfer holds a message back")
  func retriesAHeldBackMessage() async {
    let answers = AnswerQueue([
      ExpiryResult(expired: 0, heldBack: 1), ExpiryResult(expired: 1, heldBack: 0),
    ])
    lifetime.stub { $0.expireDue = { answers.next() } }
    lifetime.nextExpiry.set(wall.now - 1)
    let work = start()

    #expect(await waitUntil { expireCount == 1 })
    #expect(await sleeper.waitForSleepers(1))
    #expect(sleeper.nextDeadline == .at(.milliseconds(30_000)))
    sleeper.advance(by: .milliseconds(30_000))
    #expect(await waitUntil { expireCount == 2 })
    work.cancel()
  }

  @Test("sweeps nothing at a deadline when the session is no longer usable")
  func skipsASweepOfALockedApp() async {
    let due = wall.now + 10_000
    lifetime.nextExpiry.set(due)
    let work = start()
    #expect(await sleeper.waitForSleepers(1))

    usable.usable = false
    wall.now = due
    sleeper.advance(by: .milliseconds(10_000))

    #expect(await waitUntil { sleeper.sleeperCount == 0 })
    #expect(expireCount == 0)
    work.cancel()
  }

  @Test("waits for the new deadline when it moves")
  func followsAMovedDeadline() async {
    lifetime.nextExpiry.set(wall.now + 60_000)
    let work = start()
    #expect(await sleeper.waitForSleepers(1))

    // a message was read: its clock started, a nearer deadline came
    lifetime.nextExpiry.set(wall.now + 5_000)
    #expect(await waitUntil { sleeper.deadlines.contains(.at(.milliseconds(5_000))) })
    wall.now += 5_000
    sleeper.advance(by: .milliseconds(5_000))
    #expect(await waitUntil { expireCount == 1 })
    work.cancel()
  }

  @Test("does not start again for a value that leaves the deadline where it was")
  func ignoresARepeatedDeadline() async {
    lifetime.nextExpiry.set(wall.now + 60_000)
    let work = start()
    #expect(await sleeper.waitForSleepers(1))
    let requests = sleeper.sleepRequestCount

    lifetime.nextExpiry.set(wall.now + 60_000)
    lifetime.nextExpiry.set(wall.now + 60_000)

    // a short real wait: the count of parked waits does not move
    try? await Task.sleep(for: .milliseconds(50))
    #expect(sleeper.sleepRequestCount == requests)
    work.cancel()
  }

  @Test("sweeps and cleans up view-once items each time the app comes to the foreground")
  func sweepsOnTheForeground() async {
    let work = start()
    #expect(await waitUntil { visibility.readerCount == 1 })

    visibility.emitStart()

    #expect(await waitUntil { expireCount == 1 && consumeCount >= 1 })
    work.cancel()
  }

  @Test("sweeps nothing on the foreground while the session is not usable")
  func skipsTheForegroundSweepOfALockedApp() async {
    let work = start()
    #expect(await waitUntil { visibility.readerCount == 1 })
    usable.usable = false

    visibility.emitStart()

    try? await Task.sleep(for: .milliseconds(50))
    #expect(expireCount == 0)
    work.cancel()
  }

  @Test("consumes the view-once items as a backlog shows up, and not for none")
  func consumesTheBacklog() async {
    let work = start()
    #expect(await waitUntil { visibility.readerCount == 1 })
    #expect(consumeCount == 0)

    lifetime.viewOnceBacklog.set(2)
    #expect(await waitUntil { consumeCount == 1 })

    lifetime.viewOnceBacklog.set(0)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(consumeCount == 1)
    work.cancel()
  }

  @Test("logs the type of a failed pass and goes on")
  func logsAFailedPass() async {
    struct Boom: Error {}
    lifetime.stub { $0.expireDue = { throw Boom() } }
    lifetime.nextExpiry.set(wall.now - 1)
    let work = start()

    #expect(
      await waitUntil { sink.messages.contains { $0.contains("Message expiry pass failed") } })
    #expect(!sink.messages.joined().contains("Boom()"))
    work.cancel()
  }
}

/// The answers of a stub, handed out in order and the last one repeated.
private final class AnswerQueue<Answer: Sendable>: Sendable {
  private let state: OSAllocatedUnfairLock<[Answer]>

  init(_ answers: [Answer]) {
    state = OSAllocatedUnfairLock(initialState: answers)
  }

  func next() -> Answer {
    state.withLock { answers in
      answers.count > 1 ? answers.removeFirst() : answers[0]
    }
  }
}
