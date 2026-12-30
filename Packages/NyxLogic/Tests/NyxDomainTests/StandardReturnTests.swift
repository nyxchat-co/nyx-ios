import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The switch of the offer of Standard, the way back in the chat list and its tap. The same cases
/// as nyx-android's `StandardReturnTest`.
@Suite(.timeLimit(.minutes(1)))
struct StandardReturnTests {
  private static let dayMs: Int64 = 24 * 60 * 60 * 1000

  private let routes = FakeMediatorRouteRepository(level: .tor)
  private let tor = FakeTorRepository()
  private let session = StateCell(true)
  private let visibility = FakeAppVisibility()
  private let usable = FakeSessionUsable()
  private let nowMs = StateCell<Int64>(1_000_000)

  private func row(_ routes: FakeMediatorRouteRepository) -> ObserveStandardReturnUseCase {
    ObserveStandardReturnUseCase(
      routes: routes, tor: tor, observeSessionOpen: { [session] in session.observe() },
      visibility: visibility, nowMs: { [nowMs] in nowMs.value })
  }

  private func setLevel(_ routes: FakeMediatorRouteRepository) -> SetPrivacyLevelUseCase {
    SetPrivacyLevelUseCase(routes: routes, push: FakePushRegistrationRepository())
  }

  private func switchToStandard(
    _ routes: FakeMediatorRouteRepository, _ level: SetPrivacyLevelUseCase
  ) -> SwitchToStandardUseCase {
    SwitchToStandardUseCase(
      routes: routes, setPrivacyLevel: level, session: usable, observeStandardReturn: row(routes))
  }

  private func goBack() -> ReturnFromStandardUseCase {
    ReturnFromStandardUseCase(routes: routes, setPrivacyLevel: setLevel(routes), session: usable)
  }

  /// As a process that starts on Standard with the way back stored.
  private func cameByTheOffer() async {
    _ = await routes.setPrivacyLevel(.standard)
    routes.rememberReturnLevel(.tor)
  }

  @Test("the switch lowers to Standard as Settings does, and remembers the way back")
  func switches() async {
    let result = await switchToStandard(routes, setLevel(routes))()

    #expect(result == .applied)
    #expect(routes.calls == [.standard])
    #expect(routes.storedReturnLevel == .tor)
  }

  @Test("the switch changes nothing after a lock, at Maximum, on a linked device or when unwritten")
  func switchRefused() async {
    typealias Arrange = (FakeMediatorRouteRepository, SetPrivacyLevelUseCase, FakeSessionUsable) ->
      Void
    struct Case {
      let name: String
      let expected: PrivacyLevelResult?
      var level = PrivacyLevel.tor
      var arrange: Arrange = { _, _, _ in }
    }
    let cases = [
      Case(name: "a tap that lands after a lock", expected: nil) { $2.usable = false },
      Case(name: "Maximum", expected: nil, level: .maximum),
      Case(name: "a linked device", expected: .notChanged) { _, level, _ in
        level.setFloor { .tor }
      },
      Case(name: "an unwritten lowering", expected: .notChanged) { routes, _, _ in
        routes.lowerFails(true)
      },
    ]
    for item in cases {
      let routes = FakeMediatorRouteRepository(level: item.level)
      let level = setLevel(routes)
      let usable = FakeSessionUsable()
      item.arrange(routes, level, usable)
      let useCase = SwitchToStandardUseCase(
        routes: routes, setPrivacyLevel: level, session: usable, observeStandardReturn: row(routes))

      #expect(await useCase() == item.expected, "\(item.name)")

      #expect(routes.privacyLevel == item.level, "\(item.name)")
      #expect(routes.storedReturnLevel == nil, "\(item.name)")
    }
  }

  @Test("the tap on the row raises to Medium and forgets the way back")
  func goesBack() async {
    await cameByTheOffer()

    #expect(await goBack()() == .applied)

    #expect(routes.privacyLevel == .tor)
    #expect(routes.storedReturnLevel == nil)
  }

  @Test("the tap on the row does nothing after a lock or with nothing to go back to")
  func goBackRefused() async {
    await cameByTheOffer()
    usable.usable = false
    #expect(await goBack()() == nil)

    usable.usable = true
    let other = FakeMediatorRouteRepository(level: .standard)
    let nothing = ReturnFromStandardUseCase(
      routes: other, setPrivacyLevel: setLevel(other), session: usable)
    #expect(await nothing() == nil)

    #expect(routes.calls == [.standard])
    #expect(other.calls == [])
  }

  struct RowStep: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let eligible: Bool
    let shown: Bool
    var passedMs: Int64 = 0
    var networkChanged = false
    var switched = false
  }

  @Test("the row shows at a cold start, after a network change and once a day")
  func schedule() {
    let day = Self.dayMs
    let steps = [
      RowStep(testDescription: "a cold start", eligible: true, shown: true),
      RowStep(testDescription: "the background", eligible: false, shown: false),
      RowStep(testDescription: "back a moment later", eligible: true, shown: false),
      RowStep(
        testDescription: "another network while in front", eligible: true, shown: true,
        networkChanged: true),
      RowStep(testDescription: "the background again", eligible: false, shown: false),
      RowStep(
        testDescription: "another network while away", eligible: false, shown: false,
        networkChanged: true),
      RowStep(testDescription: "back after it", eligible: true, shown: true),
      RowStep(testDescription: "away", eligible: false, shown: false),
      RowStep(
        testDescription: "back just under a day later", eligible: true, shown: false,
        passedMs: day - 1),
      RowStep(testDescription: "away", eligible: false, shown: false),
      RowStep(
        testDescription: "back a day after it last showed", eligible: true, shown: true,
        passedMs: 1),
      RowStep(testDescription: "a clock set back", eligible: false, shown: false),
      RowStep(
        testDescription: "still due after it", eligible: true, shown: true, passedMs: -10 * day),
      RowStep(testDescription: "just switched", eligible: true, shown: false, switched: true),
    ]
    var row = ReturnRow()
    var now: Int64 = 100 * day
    for step in steps {
      now += step.passedMs
      // As the use case: the move first, then whether it may show
      if step.networkChanged { row = row.onNetworkChanged(nowMs: now) }
      if step.switched { row = row.onSwitched(nowMs: now) }
      row = row.eligibility(step.eligible, nowMs: now)
      #expect(row.shown == step.shown, "\(step.testDescription)")
    }
  }

  @Test("the row follows the app, a lock and the level")
  func rowFollows() async {
    await cameByTheOffer()
    let probe = RowProbe(row(routes))
    #expect(await waitUntil { probe.latest })

    session.value = false
    #expect(await waitUntil { !probe.latest })
    session.value = true
    #expect(await waitUntil { visibility.stopReaderCount == 1 && tor.networkReaders == 1 })
    #expect(!probe.latest)
    tor.changeNetwork()
    #expect(await waitUntil { probe.latest })

    _ = await routes.setPrivacyLevel(.tor)
    #expect(await waitUntil { !probe.latest })
  }

  @Test("Standard chosen any other way has no row, and nothing is read before the PIN")
  func noRow() async {
    session.value = false
    _ = await routes.setPrivacyLevel(.standard)
    let probe = RowProbe(row(routes))
    #expect(await waitUntil { tor.networkReaders == 1 })
    tor.changeNetwork()
    #expect(routes.returnReads == 0)

    session.value = true
    #expect(await waitUntil { routes.returnReads > 0 })

    #expect(!probe.latest)
    #expect(routes.calls == [.standard])
  }
}

private final class RowProbe: Sendable {
  private let useCase: ObserveStandardReturnUseCase
  private let value = StateCell(false)
  private let task: Task<Void, Never>

  init(_ useCase: ObserveStandardReturnUseCase) {
    self.useCase = useCase
    let value = value
    let shown = useCase()
    task = Task { for await item in shown { value.value = item } }
  }

  deinit { task.cancel() }

  var latest: Bool { value.value }
}
