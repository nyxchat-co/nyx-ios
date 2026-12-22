import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ObserveMainTorNoticeUseCase`: nyx-android's `ObserveMainTorNoticeUseCaseTest`. The wait is
/// timed on a virtual clock; the notice is read through `waitUntil`, since each source is followed
/// by a task of its own.
@Suite(.timeLimit(.minutes(1)))
struct ObserveMainTorNoticeUseCaseTests {
  private let routes = FakeMediatorRouteRepository(level: .tor)
  private let socket = FakeWebSocketRepository(connected: false)
  private let clock = TestClock()
  private let torRoute = FakeTorRepository()

  private func notices() -> NoticeProbe {
    let useCase = ObserveMainTorNoticeUseCase(
      routes: routes, connection: socket, torRoute: { [torRoute] in torRoute.route() },
      clock: clock, stalledAfter: .seconds(60))
    return NoticeProbe(useCase)
  }

  @Test("should say connecting while a dial goes through Tor, and stalled after the wait runs long")
  func connectingThenStalled() async {
    socket.isDialling = true
    let probe = notices()

    #expect(await waitUntil { probe.latest == .connecting })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(60))

    #expect(await waitUntil { probe.latest == .stalled })
  }

  @Test("should say bridging while a bridge connects, and connecting once direct runs again")
  func bridgingWhileABridgeConnects() async {
    socket.isDialling = true
    let probe = notices()
    #expect(await waitUntil { probe.latest == .connecting })

    torRoute.set(route: TorRouteState(via: .snowflake))
    #expect(await waitUntil { probe.latest == .bridging })

    torRoute.set(route: TorRouteState(via: .direct))
    #expect(await waitUntil { probe.latest == .connecting })
  }

  @Test("should say nothing on the clearnet route, while nothing is dialled and once connected")
  func silentCases() async {
    let probe = notices()
    socket.isDialling = true
    #expect(await waitUntil { probe.latest == .connecting })

    socket.connected = true
    #expect(await waitUntil { probe.latest == nil })

    socket.connected = false
    #expect(await waitUntil { probe.latest == .connecting })
    socket.isDialling = false
    #expect(await waitUntil { probe.latest == nil })

    socket.isDialling = true
    #expect(await waitUntil { probe.latest == .connecting })
    _ = await routes.setPrivacyLevel(.standard)
    #expect(await waitUntil { probe.latest == nil })
  }

  @Test("should time each wait from its own start, so an attempt that restarts reads connecting")
  func newWaitStartsOver() async {
    socket.isDialling = true
    let probe = notices()
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(60))
    #expect(await waitUntil { probe.latest == .stalled })

    socket.isDialling = false
    #expect(await waitUntil { probe.latest == nil })
    socket.isDialling = true

    #expect(await waitUntil { probe.latest == .connecting })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(59))
    #expect(probe.latest == .connecting)
  }
}

/// The latest notice of a use case, read by a task that runs until the test ends; it keeps the use
/// case, which the app's container does for the whole run.
private final class NoticeProbe: Sendable {
  private let useCase: ObserveMainTorNoticeUseCase
  private let value = StateCell<MainTorNotice?>(nil)
  private let task: Task<Void, Never>

  init(_ useCase: ObserveMainTorNoticeUseCase) {
    self.useCase = useCase
    let value = value
    let notices = useCase()
    task = Task { for await notice in notices { value.value = notice } }
  }

  deinit { task.cancel() }

  var latest: MainTorNotice? { value.value }
}
