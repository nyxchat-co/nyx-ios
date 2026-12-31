import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `RetireDeviceUseCase`. Ported from nyx-android's `RetireDeviceUseCaseTest`: the restart that
/// ends Android's erase is the route to Welcome here.
@Suite(.timeLimit(.minutes(1)))
struct RetireDeviceUseCaseTests {
  private final class Teardown: SessionTeardown {
    let timeline: Timeline
    let failure: (any Error)?

    init(_ timeline: Timeline, failure: (any Error)? = nil) {
      self.timeline = timeline
      self.failure = failure
    }

    @MainActor
    func onLogout() async throws {
      timeline.record("logout")
      if let failure { throw failure }
    }
  }

  private final class Wipe: DeviceWipe {
    let timeline: Timeline
    let gate: TestGate?
    let failure: (any Error)?

    init(_ timeline: Timeline, gate: TestGate? = nil, failure: (any Error)? = nil) {
      self.timeline = timeline
      self.gate = gate
      self.failure = failure
    }

    func wipe() async throws {
      timeline.record("wipe")
      try? await gate?.wait()
      if let failure { throw failure }
    }
  }

  private struct Notice: ErasedNoticeStore {
    let timeline: Timeline
    func mark(_ notice: ErasedNotice) { timeline.record("notice") }
    func consume() -> ErasedNotice? { nil }
  }

  private struct Routing: ErasedPhoneRouting {
    let timeline: Timeline
    func routeToWelcome() { timeline.record("route") }
  }

  private let timeline = Timeline()

  private func disconnect(failure: (any Error & Sendable)? = nil)
    -> StubNoParamsUseCase<AppResult<Void>>
  {
    let timeline = timeline
    return StubNoParamsUseCase(answer: {
      timeline.record("disconnect")
      if let failure { throw failure }
      return .success(())
    })
  }

  private func useCase(
    teardown: Teardown? = nil, disconnect: StubNoParamsUseCase<AppResult<Void>>? = nil,
    wipe: Wipe? = nil
  ) -> RetireDeviceUseCase {
    RetireDeviceUseCase(
      teardown: teardown ?? Teardown(timeline),
      disconnectWebSocket: disconnect ?? self.disconnect(),
      wipe: wipe ?? Wipe(timeline), erasedNotice: Notice(timeline: timeline),
      routing: Routing(timeline: timeline))
  }

  @Test(
    "runs the logout teardown first, then disconnects, wipes, leaves the note and routes to Welcome"
  )
  func runsTheStepsInOrder() async throws {
    try await useCase()()

    #expect(timeline.events == ["logout", "disconnect", "wipe", "notice", "route"])
  }

  @Test("a logout teardown that fails does not stop the erase")
  func failingTeardownDoesNotStopTheErase() async throws {
    try await useCase(teardown: Teardown(timeline, failure: TestFailure("gate closed")))()

    #expect(timeline.events == ["logout", "disconnect", "wipe", "notice", "route"])
  }

  @Test("a socket that will not disconnect does not stop the erase")
  func failingDisconnectDoesNotStopTheErase() async throws {
    try await useCase(disconnect: disconnect(failure: TestFailure("gone")))()

    #expect(timeline.events == ["logout", "disconnect", "wipe", "notice", "route"])
  }

  @Test("a socket whose disconnect answers an error does not stop the erase")
  func disconnectErrorResultDoesNotStopTheErase() async throws {
    let answering = StubNoParamsUseCase<AppResult<Void>>(
      .error(.generalError(message: "no socket")))

    try await useCase(disconnect: answering)()

    #expect(timeline.events == ["logout", "wipe", "notice", "route"])
  }

  @Test("a failing wipe reaches the caller, leaves no note and does not route")
  func failingWipeReachesTheCaller() async {
    let wipe = Wipe(timeline, failure: TestFailure("disk"))

    await #expect(throws: TestFailure.self) { try await useCase(wipe: wipe)() }

    #expect(!timeline.events.contains("route"))
    #expect(!timeline.events.contains("notice"))
  }

  @Test(
    "a caller that is cancelled mid erase cannot stop it, so a lock cannot leave a half erased phone"
  )
  func cancelledCallerCannotStopTheErase() async throws {
    let gate = TestGate()
    let retiring = useCase(wipe: Wipe(timeline, gate: gate))
    let caller = Task { try await retiring() }
    await waitUntil { timeline.events.contains("wipe") }

    caller.cancel()
    gate.open()
    _ = try? await caller.value

    #expect(await waitUntil { timeline.events.contains("route") })
    #expect(timeline.events == ["logout", "disconnect", "wipe", "notice", "route"])
  }
}
