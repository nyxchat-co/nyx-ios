import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AwaitInviteConnectionUseCaseTests {
  struct Case: Sendable {
    let level: PrivacyLevel
    let status: NetworkStatus
    let waits: Duration
    let outcome: AwaitInviteConnectionUseCase.Outcome
  }

  let socket = FakeWebSocketRepository(connected: false)
  let network = FakeNetworkConnectivityRepository()
  let locked = StateCell(false)
  let clock = TestClock()
  /// What `onWaiting` was told, in order.
  let told = StateCell([Bool]())

  private func wait(level: PrivacyLevel = .standard) -> Task<
    AwaitInviteConnectionUseCase.Outcome, any Error
  > {
    let useCase = AwaitInviteConnectionUseCase(
      observeConnection: ObserveWebSocketConnectionUseCase(webSocketRepository: socket),
      routes: FakeMediatorRouteRepository(level: level), network: network,
      observeIsLocked: { [locked] in locked.observe() }, clock: clock)
    return Task { [told] in
      try await useCase { told.value = told.value + [$0] }
    }
  }

  @Test("a socket that is up is not waited for, and the screen says nothing")
  func connectedAtOnce() async throws {
    socket.connected = true

    let outcome = try await wait().value

    #expect(outcome == .connected)
    #expect(told.value.isEmpty)
  }

  @Test("a socket that comes up while the flow waits ends the wait")
  func connectsWhileWaiting() async throws {
    let waiting = wait()
    #expect(await waitUntil { clock.sleeperCount == 1 })
    #expect(told.value == [true])

    clock.advance(by: .seconds(3))
    socket.connected = true
    let outcome = try await waiting.value

    #expect(outcome == .connected)
    #expect(told.value == [true, false])
  }

  @Test(
    "a socket that never comes up is waited for longer through Tor, and says whether there is a network",
    arguments: [
      Case(level: .standard, status: .noConnection, waits: .seconds(10), outcome: .noNetwork),
      Case(level: .standard, status: .connected, waits: .seconds(10), outcome: .unreachable),
      Case(level: .tor, status: .poorConnection, waits: .seconds(60), outcome: .unreachable),
      Case(level: .maximum, status: .connected, waits: .seconds(60), outcome: .unreachable),
    ])
  func neverConnects(item: Case) async throws {
    network.setStatus(item.status)
    let waiting = wait(level: item.level)
    #expect(await waitUntil { clock.sleeperCount == 1 })

    clock.advance(by: item.waits - .milliseconds(1))
    #expect(clock.sleeperCount == 1)
    clock.advance(by: .milliseconds(1))
    let outcome = try await waiting.value

    #expect(outcome == item.outcome)
  }

  @Test("the app locking ends the wait at once, as a cancellation")
  func lockEndsTheWait() async {
    let waiting = wait()
    #expect(await waitUntil { clock.sleeperCount == 1 })

    locked.value = true

    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(told.value == [true, false])
  }
}
