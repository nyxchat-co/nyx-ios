import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `MainTorWait`: what the strip says of the waiting for Tor, row by row.
@Suite
struct MainTorWaitTests {
  enum Step: Sendable {
    case take(MainTorWait.Input)
    case seconds(Int)
    case shows(MainTorNotice?)
  }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let steps: [Step]
  }

  private static let dialling: [Step] = [
    .take(.session(open: true)), .take(.tor(true)), .take(.dialling(true)),
  ]
  private static let up = Step.take(.connected(true))
  private static let down = Step.take(.connected(false))

  private static let firstConnect = Row(
    testDescription: "the first connect of a session is quiet for 30 s",
    steps: dialling + [
      .shows(.quiet), .seconds(29), .shows(.quiet), .seconds(1), .shows(.connecting), up,
      .shows(nil),
    ])

  private static let shortDrop = Row(
    testDescription: "a drop after a connect is quiet for 20 s",
    steps: dialling + [
      up, down, .shows(.quiet), .seconds(19), .shows(.quiet), .seconds(1), .shows(.connecting),
      up, .shows(nil),
    ])

  private static let flapping = Row(
    testDescription: "drops that follow each other closely add up",
    steps: dialling + [
      up, down, .seconds(10), .shows(.quiet), up, .seconds(5), down, .seconds(10),
      .shows(.quiet), up, .seconds(5), down, .seconds(9), .shows(.quiet), .seconds(1),
      .shows(.connecting),
    ])

  private static let paidBack = Row(
    testDescription: "as much uptime as the waiting pays it back",
    steps: dialling + [
      up, down, .seconds(19), up, .seconds(19), down, .seconds(19), .shows(.quiet),
    ])

  private static let stall = Row(
    testDescription: "90 s of waiting is stalled, and a bridge is named before that",
    steps: dialling + [
      .take(.bridging(true)), .shows(.quiet), .seconds(30), .shows(.bridging),
      .take(.bridging(false)), .shows(.connecting), .seconds(59), .shows(.connecting),
      .seconds(1), .shows(.stalled),
    ])

  private static let capped = Row(
    testDescription: "a long outage is remembered as 90 s and no more",
    steps: dialling + [
      up, down, .seconds(600), up, .seconds(71), down, .shows(.quiet), .seconds(1),
      .shows(.connecting),
    ])

  private static let routeTurnedOn = Row(
    testDescription: "a socket that was up before any wait is no connect over Tor",
    steps: [
      .take(.session(open: true)), .take(.tor(true)), up, .take(.dialling(true)), down,
      .seconds(29), .shows(.quiet), .seconds(1), .shows(.connecting),
    ])

  private static let lock = Row(
    testDescription: "a lock forgets the waiting and the connect",
    steps: dialling + [
      up, down, .seconds(120), .shows(.stalled), .take(.session(open: false)), .shows(nil),
      .seconds(60), .take(.session(open: true)), .shows(.quiet), .seconds(29), .shows(.quiet),
      .seconds(1), .shows(.connecting),
    ])

  private static let background = Row(
    testDescription: "the background freezes the waiting",
    steps: dialling + [
      .seconds(15), .take(.foreground(false)), .seconds(600), .take(.foreground(true)),
      .shows(.quiet), .seconds(14), .shows(.quiet), .seconds(1), .shows(.connecting),
    ])

  private static let noNetwork = Row(
    testDescription: "no network freezes the waiting and the paying back",
    steps: dialling + [
      up, down, .seconds(15), up, .take(.online(false)), .seconds(600), .take(.online(true)),
      down, .seconds(4), .shows(.quiet), .seconds(1), .shows(.connecting),
    ])

  private static let notDialled = Row(
    testDescription: "nothing is said or counted while nothing is dialled",
    steps: dialling + [
      .seconds(29), .take(.dialling(false)), .shows(nil), .seconds(600),
      .take(.dialling(true)), .shows(.quiet), .seconds(1), .shows(.connecting),
    ])

  private static let clearnet = Row(
    testDescription: "the clearnet says nothing, and Tor turned on again starts over",
    steps: dialling + [
      .seconds(120), .take(.tor(false)), .shows(nil), .seconds(60), .take(.tor(true)),
      .shows(.quiet),
    ])

  @Test(
    "what the strip says",
    arguments: [
      firstConnect, shortDrop, flapping, paidBack, stall, capped, routeTurnedOn, lock,
      background, noNetwork, notDialled, clearnet,
    ])
  func table(row: Row) {
    var wait = MainTorWait(stalledAfter: AppConstants.Mediator.onionStalledAfter)

    for (index, step) in row.steps.enumerated() {
      switch step {
      case .take(let input): wait.take(input)
      case .seconds(let seconds): wait.pass(.seconds(seconds))
      case .shows(let notice): #expect(wait.notice == notice, "step \(index)")
      }
    }
  }
}

/// `ObserveMainTorNoticeUseCase`: the streams into `MainTorWait` and its timer, on a virtual clock.
/// Each source is followed by a task of its own, so a test waits for what a change does: the
/// notice, or the deadline of the timer.
@Suite(.timeLimit(.minutes(1)))
struct ObserveMainTorNoticeUseCaseTests {
  private let routes = FakeMediatorRouteRepository(level: .tor)
  private let socket = FakeWebSocketRepository(connected: false)
  private let clock = TestClock()
  private let torRoute = FakeTorRepository()
  private let session = StateCell(true)
  private let visibility = FakeAppVisibility()
  private let network = FakeNetworkConnectivityRepository()

  private func notices() -> NoticeProbe {
    socket.isDialling = true
    let useCase = ObserveMainTorNoticeUseCase(
      routes: routes, connection: socket, torRoute: { [torRoute] in torRoute.route() },
      observeSessionOpen: { [session] in session.observe() }, visibility: visibility,
      network: network, clock: clock)
    return NoticeProbe(useCase)
  }

  /// Whether the one timer comes to be set `duration` from now.
  private func timerSet(in duration: Duration) async -> Bool {
    await waitUntil { clock.deadlines == [clock.now.advanced(by: duration)] }
  }

  private func timerGone() async -> Bool {
    await waitUntil { clock.sleeperCount == 0 }
  }

  @Test("should be quiet, then connecting, then stalled, as the waiting goes on")
  func quietConnectingStalled() async {
    let probe = notices()
    #expect(await timerSet(in: .seconds(30)))
    #expect(await waitUntil { probe.latest == .quiet })

    clock.advance(by: .seconds(30))
    #expect(await waitUntil { probe.latest == .connecting })
    #expect(await timerSet(in: .seconds(60)))
    torRoute.set(route: TorRouteState(via: .snowflake))
    #expect(await waitUntil { probe.latest == .bridging })
    clock.advance(by: .seconds(60))

    #expect(await waitUntil { probe.latest == .stalled })
    socket.connected = true
    #expect(await waitUntil { probe.latest == nil })
  }

  @Test("should end the wait when the session locks, and start quiet after the next unlock")
  func lockEndsTheWait() async {
    let probe = notices()
    #expect(await timerSet(in: .seconds(30)))
    clock.advance(by: .seconds(25))

    session.value = false
    #expect(await timerGone())
    #expect(await waitUntil { probe.latest == nil })
    session.value = true

    #expect(await timerSet(in: .seconds(30)))
    #expect(await waitUntil { probe.latest == .quiet })
  }

  @Test("should stop counting in the background and with no network, and go on where it stood")
  func pauses() async {
    let probe = notices()
    #expect(await timerSet(in: .seconds(30)))
    clock.advance(by: .seconds(10))

    visibility.visible = false
    visibility.emitStop()
    #expect(await timerGone())
    clock.advance(by: .seconds(600))
    visibility.visible = true
    visibility.emitStart()
    #expect(await timerSet(in: .seconds(20)))

    network.setStatus(.noConnection)
    #expect(await timerGone())
    clock.advance(by: .seconds(600))
    network.setStatus(.connected)
    #expect(await timerSet(in: .seconds(20)))
    #expect(probe.latest == .quiet)
  }

  @Test("should say nothing on the clearnet route")
  func clearnet() async {
    let probe = notices()
    #expect(await waitUntil { probe.latest == .quiet })

    _ = await routes.setPrivacyLevel(.standard)

    #expect(await waitUntil { probe.latest == nil })
    #expect(await timerGone())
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
