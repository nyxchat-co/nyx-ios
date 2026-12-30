import NyxFixtures
import NyxFoundation
import NyxNetwork
import NyxOnion
import NyxTestSupport
import NyxTor
import Testing

@testable import NyxWhistle

/// `OnionMediatorDialer`: nyx-android's `MediatorSocketDialerTest`, onion half. Nothing is dialled:
/// a dial is made ready and read, and its socket is never opened.
@Suite(.timeLimit(.minutes(1)))
struct OnionMediatorDialerTests {
  private func dialer(
    tor: StillTor, ports: RecordingPorts = RecordingPorts(),
    hosts: OnionHosts = OnionFixtures.hosts,
    clock: any Clock<Duration> = ContinuousClock()
  ) -> OnionMediatorDialer {
    OnionMediatorDialer(
      onion: mainOnionRoute(tor: tor, ports: ports, hosts: hosts, clock: clock),
      log: NyxLog(.whistles))
  }

  @Test(
    "a dial goes to ws://<host>/ws on the socket key, and a dead host is followed by the next",
    arguments: [
      (attempt: 0, host: OnionFixtures.live), (attempt: 1, host: OnionFixtures.spare),
      (attempt: 2, host: OnionFixtures.live), (attempt: 5, host: OnionFixtures.spare),
    ])
  func dialsTheHostOfTheAttempt(attempt: Int, host: String) async throws {
    let ports = RecordingPorts()

    let dial = try #require(
      try await dialer(tor: StillTor(.ready), ports: ports).prepare(attempt: attempt)
        as? OnionMediatorDialer.Dial)

    #expect(dial.url.absoluteString == "ws://\(host)/ws")
    #expect(dial.route == .onion)
    #expect(ports.opened == [MainOnionRoute.keySocket])
  }

  @Test("a Tor that cannot be started is a failed try, which backs off")
  func failedStart() async throws {
    let clock = TestClock()
    let tor = StillTor(.failed(code: "client_init"), route: TorRoute())
    let waiting = Task { try await dialer(tor: tor, clock: clock).prepare(attempt: 0) == nil }
    try #require(await clock.waitForSleepers(1))

    clock.advance(by: AppConstants.Mediator.onionTorWait)

    #expect(try await waiting.value)
  }

  @Test("an authentication the dialer hears starts the count of failed dials again")
  func authenticationKeepsThePort() async throws {
    let ports = RecordingPorts()
    let dialer = dialer(tor: StillTor(.ready), ports: ports)

    _ = try await dialer.prepare(attempt: 0)
    _ = try await dialer.prepare(attempt: 1)
    dialer.onAuthenticated()
    _ = try await dialer.prepare(attempt: 0)

    #expect(ports.closed.isEmpty)
  }

  @Test(
    "Tor that is not ready in time is said apart from a build with no onion address, which dials nothing"
  )
  func noDial() async throws {
    let clock = TestClock()
    let waiting = Task {
      try await dialer(tor: StillTor(.off), clock: clock).prepare(attempt: 0)
    }
    try #require(await clock.waitForSleepers(1))
    clock.advance(by: AppConstants.Mediator.onionTorWait)

    await #expect(throws: MediatorRouteNotReady.self) { _ = try await waiting.value }
    let unbaked = try await dialer(tor: StillTor(.ready), hosts: .none).prepare(attempt: 0)
    #expect(unbaked == nil)
  }
}
