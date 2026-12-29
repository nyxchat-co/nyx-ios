import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `DuressWipe`: the erase that follows a duress PIN, in its order, with no network call and no
/// marker. Ported from nyx-android's `DuressWipeTest`; the route to Welcome stands for the restart.
@Suite(.timeLimit(.minutes(1)))
struct DuressWipeTests {
  private final class Session: SessionLocking {
    let timeline: Timeline
    let open: Bool
    let closeGate: TestGate?

    init(_ timeline: Timeline, open: Bool = true, closeGate: TestGate? = nil) {
      self.timeline = timeline
      self.open = open
      self.closeGate = closeGate
    }

    func onLocked() -> Bool {
      timeline.record("locked:\(open)")
      return open
    }

    func awaitLockClose() async {
      timeline.record("close wait")
      try? await closeGate?.wait()
      timeline.record("closed")
    }
  }

  private struct Traces: DeviceTraces {
    let timeline: Timeline
    func clear() async { timeline.record("traces") }
  }

  private final class Wipe: DeviceWipe {
    let timeline: Timeline
    let failingRuns: OSAllocatedUnfairLock<Int>

    init(_ timeline: Timeline, failingRuns: Int = 0) {
      self.timeline = timeline
      self.failingRuns = OSAllocatedUnfairLock(initialState: failingRuns)
    }

    func wipe() async throws {
      timeline.record("wipe")
      let fails = failingRuns.withLock { runs -> Bool in
        defer { runs = max(runs - 1, 0) }
        return runs > 0
      }
      if fails { throw StubFailure() }
    }
  }

  private struct Routing: ErasedPhoneRouting {
    let timeline: Timeline
    func routeToWelcome() { timeline.record("route") }
  }

  private struct StubFailure: Error {}

  private let timeline = Timeline()
  private let clock = TestClock()

  private func duress(
    session: Session? = nil, gate: KeyGate? = nil, wipe: Wipe? = nil
  ) -> DuressWipe {
    DuressWipe(
      keyGate: gate ?? KeyGate(), authState: session ?? Session(timeline),
      traces: Traces(timeline: timeline), wipe: wipe ?? Wipe(timeline),
      routing: Routing(timeline: timeline), clock: clock)
  }

  @Test(
    "closes the gate, locks the session and waits for its close, clears the traces, wipes and routes"
  )
  func order() async {
    let gate = KeyGate.opened()

    await duress(gate: gate).run()

    #expect(!gate.isOpen)
    #expect(!gate.holdsKeys)
    #expect(
      timeline.events == ["locked:true", "close wait", "closed", "traces", "wipe", "route"])
  }

  @Test("does not wait for a close when no session was open, as at the login")
  func noSession() async {
    await duress(session: Session(timeline, open: false)).run()

    #expect(timeline.events == ["locked:false", "traces", "wipe", "route"])
  }

  @Test("stops waiting for the close at its bound and goes on")
  func boundedWait() async {
    let gate = TestGate()
    let run = Task { await duress(session: Session(timeline, closeGate: gate)).run() }
    #expect(await waitUntil { clock.sleeperCount == 1 })

    clock.advance(by: AppConstants.WebSocket.sessionCloseInboundWait + .seconds(1))
    await run.value

    #expect(timeline.events.suffix(3) == ["traces", "wipe", "route"])
    gate.open()
  }

  @Test(
    "runs the wipe once more when it throws, and routes whatever came of it", arguments: [1, 2])
  func wipeRetried(failingRuns: Int) async {
    await duress(wipe: Wipe(timeline, failingRuns: failingRuns)).run()

    #expect(timeline.events.suffix(4) == ["traces", "wipe", "wipe", "route"])
  }

  @Test("runs to its end when the caller is cancelled while it waits")
  func notCancelled() async {
    let gate = TestGate()
    let run = Task { await duress(session: Session(timeline, closeGate: gate)).run() }
    #expect(await waitUntil { timeline.events.contains("close wait") })

    run.cancel()
    gate.open()
    await run.value

    #expect(timeline.events.suffix(3) == ["traces", "wipe", "route"])
  }
}
