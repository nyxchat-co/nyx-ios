import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `OfferWait`: when Standard is offered to a person whose chats wait for Tor, row by row. The same
/// table as nyx-android's `ObserveStandardOfferUseCaseTest`.
@Suite
struct OfferWaitTests {
  /// What a step changes, and after how much time the offer is read.
  struct Step: Sendable {
    let afterMs: Int
    let offered: PrivacyLevel?
    var change: (@Sendable (inout OfferReading) -> Void)?
  }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let steps: [Step]
  }

  private static func step(
    _ afterMs: Int, _ offered: PrivacyLevel?,
    _ change: (@Sendable (inout OfferReading) -> Void)? = nil
  ) -> Step {
    Step(afterMs: afterMs, offered: offered, change: change)
  }

  private static let rows: [Row] = [
    Row(
      testDescription: "5 minutes while no round of routes has failed",
      steps: [step(299_999, nil), step(1, .tor)]),
    Row(
      testDescription: "3 minutes once one has",
      steps: [step(60_000, nil) { $0.roundFailed = true }, step(119_999, nil), step(1, .tor)]),
    Row(
      testDescription: "at once when a round fails after the 3 minutes",
      steps: [step(200_000, nil), step(0, .tor) { $0.roundFailed = true }]),
    Row(
      testDescription: "it stays while the same wait goes on, whatever the routes do next",
      steps: [
        step(0, nil) { $0.roundFailed = true }, step(180_000, .tor),
        step(1_000, .tor) { $0.roundFailed = false },
      ]),
    Row(
      testDescription: "a level without Tor offers nothing",
      steps: [step(0, nil) { $0.level = .standard }, step(600_000, nil)]),
    Row(
      testDescription: "Maximum is offered too",
      steps: [step(0, nil) { $0.level = .maximum }, step(300_000, .maximum)]),
    Row(
      testDescription: "a lock takes it away and starts the wait over",
      steps: [
        step(300_000, .tor),
        step(0, nil) {
          $0.session = .locked
          $0.dialling = false
        },
        step(600_000, nil),
        step(299_999, nil) {
          $0.session = .open
          $0.dialling = true
        },
        step(1, .tor),
      ]),
    Row(
      testDescription: "a parked session keeps the wait, and counts nothing",
      steps: [
        step(200_000, nil),
        step(0, nil) {
          $0.session = .parked
          $0.dialling = false
        },
        step(600_000, nil),
        step(99_999, nil) {
          $0.session = .open
          $0.dialling = true
        },
        step(1, .tor),
        step(0, nil) { $0.session = .parked },
        step(0, .tor) { $0.session = .open },
      ]),
    Row(
      testDescription: "the background hides it, and counts nothing",
      steps: [
        step(200_000, nil), step(600_000, nil) { $0.foreground = false },
        step(99_999, nil) { $0.foreground = true }, step(1, .tor),
        step(0, nil) { $0.foreground = false }, step(0, .tor) { $0.foreground = true },
      ]),
    Row(
      testDescription: "no network hides it, and counts nothing",
      steps: [
        step(200_000, nil), step(600_000, nil) { $0.online = false },
        step(99_999, nil) { $0.online = true }, step(1, .tor),
        step(0, nil) { $0.online = false },
      ]),
    Row(
      testDescription: "with Tor connected a silent server is not waited on, and what is due stays",
      steps: [
        step(200_000, nil) { $0.tor = .connecting(percent: 10) },
        step(3_600_000, nil) { $0.tor = .connected },
        step(99_999, nil) { $0.tor = .connecting(percent: 10) }, step(1, .tor),
        step(3_600_000, .tor) { $0.tor = .connected },
      ]),
    Row(
      testDescription: "a dial that is paused offers nothing",
      steps: [
        step(200_000, nil), step(600_000, nil) { $0.dialling = false },
        step(99_999, nil) { $0.dialling = true }, step(1, .tor),
      ]),
    Row(
      testDescription: "a clock Tor calls wrong offers nothing, while it tries again too",
      steps: [
        step(0, nil) { $0.tor = .failed(.clockSkewed) },
        step(1_000, nil) { $0.tor = .connecting(percent: 10) }, step(600_000, nil),
        step(0, .tor) { $0.tor = .failed(.blocked) },
      ]),
    Row(
      testDescription: "a clock the server's frames call wrong offers nothing",
      steps: [
        step(0, nil) { $0.clockFault = true }, step(600_000, nil),
        step(0, .tor) { $0.clockFault = false },
      ]),
    Row(
      testDescription: "connecting takes it away, and the next wait is counted from nothing",
      steps: [
        step(300_000, .tor), step(0, nil) { $0.connected = true },
        step(299_999, nil) { $0.connected = false }, step(1, .tor),
      ]),
    Row(
      testDescription: "a connection that comes up between drops is no wait of minutes",
      steps: [
        step(200_000, nil), step(1_000, nil) { $0.connected = true },
        step(200_000, nil) { $0.connected = false },
      ]),
  ]

  /// At Medium with a session open, a dial under way, a network, the app in front.
  private static let start = OfferReading(
    session: .open, level: .tor, dialling: true, online: true, foreground: true)

  @Test("the offer follows the wait for the socket", arguments: rows)
  func follows(_ row: Row) {
    var now: Duration = .zero
    var wait = OfferWait().after(Self.start, at: now)
    for (index, step) in row.steps.enumerated() {
      var reading = wait.reading
      step.change?(&reading)
      wait = wait.after(reading, at: now)
      now += .milliseconds(step.afterMs)
      // What the use case's timer does
      wait = wait.after(wait.reading, at: now)
      #expect(wait.offeredAt == step.offered, "step \(index)")
    }
  }
}

/// `ObserveStandardOfferUseCase`: the flows and the timer around `OfferWait`, and that it only
/// offers.
@Suite(.timeLimit(.minutes(1)))
struct ObserveStandardOfferUseCaseTests {
  private let clock = TestClock()
  private let routes = FakeMediatorRouteRepository(level: .tor)
  private let socket = FakeWebSocketRepository(connected: false)
  private let tor = FakeTorRepository()
  private let session = StateCell(SessionLock.open)
  private let visibility = FakeAppVisibility()
  private let network = FakeNetworkConnectivityRepository()
  private let main = StateCell(true)

  private func offer() -> OfferProbe {
    socket.isDialling = true
    let useCase = ObserveStandardOfferUseCase(
      routes: routes, connection: socket, tor: tor,
      observeSession: { [session] in session.observe() }, visibility: visibility,
      network: network, isMainDevice: { [main] in main.value }, clock: clock)
    return OfferProbe(useCase)
  }

  private func timerSet(in duration: Duration) async -> Bool {
    await waitUntil { clock.deadlines == [clock.now.advanced(by: duration)] }
  }

  private let medium = StandardOffer(level: .tor, linked: false)

  @Test("offers Medium on the main device after 5 minutes, and never moves the level")
  func offersAndNeverSwitches() async {
    let probe = offer()
    #expect(await timerSet(in: .seconds(300)))

    clock.advance(by: .seconds(300))
    #expect(await waitUntil { probe.latest == medium })
    clock.advance(by: .seconds(6 * 60 * 60))

    #expect(probe.latest?.canSwitch == true)
    #expect(routes.privacyLevel == .tor)
    #expect(routes.calls == [])
  }

  @Test("after a round of routes has failed, offers after 3 minutes")
  func failedRound() async {
    let probe = offer()
    #expect(await timerSet(in: .seconds(300)))

    tor.set(route: TorRouteState(unreachable: true))
    #expect(await timerSet(in: .seconds(180)))
    clock.advance(by: .seconds(180))

    #expect(await waitUntil { probe.latest == medium })
  }

  @Test("a network Tor cannot use is not waited on, whatever the app's status says")
  func signInPortal() async {
    let probe = offer()
    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(200))

    // Behind a sign-in portal the status stays connected: its check asks nobody over Tor
    tor.set(route: TorRouteState(offline: true))
    #expect(await waitUntil { clock.sleeperCount == 0 })
    clock.advance(by: .seconds(600))
    #expect(probe.latest == nil)

    tor.set(route: TorRouteState())
    #expect(await timerSet(in: .seconds(100)))
  }

  @Test("with Tor connected and the server silent for an hour there is no offer")
  func silentServer() async {
    tor.set(.connected)
    let probe = offer()
    #expect(await waitUntil { probe.useCase.wait.reading.tor == .connected })
    #expect(await waitUntil { probe.useCase.wait.reading.session == .open })

    clock.advance(by: .seconds(3_600))

    #expect(await !waitUntil(timeout: .milliseconds(300)) { probe.latest != nil })
    #expect(probe.useCase.wait.offeredAt == nil)
  }

  @Test("after the second Keep waiting nothing is offered any more")
  func keptTwice() async {
    let probe = offer()
    for _ in 0..<2 {
      #expect(await timerSet(in: .seconds(300)))
      clock.advance(by: .seconds(300))
      #expect(await waitUntil { probe.latest == medium })
      probe.useCase.keepWaiting()
      #expect(await waitUntil { probe.latest == nil })
      socket.connected = true
      #expect(await waitUntil { probe.useCase.wait.reading.connected })
      socket.connected = false
    }

    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(300))
    #expect(await waitUntil { probe.useCase.wait.due })

    #expect(probe.useCase.wait.offeredAt == nil)
    #expect(probe.latest == nil)
  }

  @Test("a linked device and Maximum get no switch")
  func noSwitch() async {
    main.value = false
    let probe = offer()
    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(300))
    #expect(await waitUntil { probe.latest == StandardOffer(level: .tor, linked: true) })

    #expect(probe.latest?.canSwitch == false)
    #expect(StandardOffer(level: .maximum, linked: false).canSwitch == false)
  }

  @Test("a lock closes the offer, and the next unlock starts over")
  func lock() async {
    let probe = offer()
    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(300))
    #expect(await waitUntil { probe.latest == medium })

    session.value = .locked
    #expect(await waitUntil { probe.latest == nil })
    session.value = .open

    #expect(await timerSet(in: .seconds(300)))
  }

  @Test("a parked session keeps the wait for whoever comes back without a PIN")
  func park() async {
    let probe = offer()
    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(200))

    session.value = .parked
    #expect(await waitUntil { probe.useCase.wait.reading.session == .parked })
    clock.advance(by: .seconds(600))
    #expect(probe.latest == nil)
    session.value = .open

    #expect(await timerSet(in: .seconds(100)))
  }

  @Test("after Keep waiting nothing is offered, across a lock, until the socket has connected")
  func keepWaiting() async {
    let probe = offer()
    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(300))
    #expect(await waitUntil { probe.latest == medium })

    // Two taps on one sheet are one "Keep waiting"
    probe.useCase.keepWaiting()
    probe.useCase.keepWaiting()
    #expect(await waitUntil { probe.latest == nil })
    session.value = .locked
    #expect(await waitUntil { probe.useCase.wait.reading.session == .locked })
    session.value = .open
    // The wait starts over after the lock, and reaches its limit again with nothing to offer
    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(300))
    #expect(await waitUntil { probe.useCase.wait.due })
    #expect(probe.useCase.wait.offeredAt == nil)
    #expect(probe.latest == nil)

    socket.connected = true
    #expect(await waitUntil { clock.sleeperCount == 0 })
    socket.connected = false
    #expect(await timerSet(in: .seconds(300)))
    clock.advance(by: .seconds(300))

    #expect(await waitUntil { probe.latest == medium })
  }
}

/// The latest offer of a use case, read by a task that runs until the test ends.
private final class OfferProbe: Sendable {
  let useCase: ObserveStandardOfferUseCase
  private let value = StateCell<StandardOffer?>(nil)
  private let task: Task<Void, Never>

  init(_ useCase: ObserveStandardOfferUseCase) {
    self.useCase = useCase
    let value = value
    let offers = useCase()
    task = Task { for await offer in offers { value.value = offer } }
  }

  deinit { task.cancel() }

  var latest: StandardOffer? { value.value }
}
