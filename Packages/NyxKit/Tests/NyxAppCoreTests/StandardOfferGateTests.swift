import NyxDomain
import NyxNetwork
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxPersistence

/// What the offer of Standard and the way back wait for: the PIN. The real container, over the
/// database of its own that a PIN opens.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct StandardOfferGateTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  private func harness(_ level: PrivacyLevel) throws -> ContainerHarness {
    let harness = try ContainerHarness(
      routeStore: .chosen(level, preferences: preferences))
    try harness.makeDatabase()
    harness.container.authenticationStateManager.setSetupCompletedState(true)
    return harness
  }

  private func signIn(_ container: AppContainer) async throws {
    container.keyGate.load(.testKeys())
    try await container.authenticationStateManager.onLoginSuccess()
  }

  @Test("no offer before the PIN, however long Tor is waited for")
  func noOffer() async throws {
    let harness = try harness(.tor)
    let container = harness.container
    let clock = TestClock()
    let socket = FakeWebSocketRepository(connected: false)
    socket.isDialling = true
    let observe = container.makeStandardOffer(connection: socket, clock: clock)
    let offers = Latest(observe())

    // Nothing counts, so no timer is set
    #expect(await !waitUntil(timeout: .milliseconds(500)) { clock.sleeperCount > 0 })
    clock.advance(by: .seconds(600))
    #expect((offers.value ?? nil) == nil)

    try await signIn(container)
    defer { container.keyGate.close() }

    #expect(await waitUntil { clock.sleeperCount == 1 })
    clock.advance(by: .seconds(300))
    #expect(await waitUntil { (offers.value ?? nil)?.level == .tor })
  }

  @Test("no way back before the PIN, and the stored level is not read")
  func noRow() async throws {
    let harness = try harness(.standard)
    let container = harness.container
    preferences.putString(MediatorRouteStore.keyReturnLevel, "tor")
    let shown = Latest(container.observeStandardReturn())

    #expect(await !waitUntil(timeout: .milliseconds(500)) { shown.value == true })

    try await signIn(container)
    defer { container.keyGate.close() }

    #expect(await waitUntil { shown.value == true })
  }

  @Test("an inactive app or anything drawn over the root covers the offer")
  func covered() {
    func covered(
      active: Bool = true, call: Bool = false, group: Bool = false, warning: Bool = false,
      asking: Bool = false
    ) -> Bool {
      AppRootView.isOfferCovered(
        isSceneActive: active, showsCall: call, showsGroupCall: group, showsWarning: warning,
        isAsking: asking)
    }

    #expect(!covered())
    #expect(covered(active: false))
    #expect(covered(call: true))
    #expect(covered(group: true))
    #expect(covered(warning: true))
    #expect(covered(asking: true))
  }

  @Test("the root draws the offer only past onboarding and the PIN, under no gate and uncovered")
  func root() {
    let offer = StandardOffer(level: .tor, linked: false)
    let cases: [(past: Bool, pin: Bool, blocked: Bool, covered: Bool, drawn: Bool)] = [
      (true, true, false, false, true), (false, true, false, false, false),
      (true, false, false, false, false), (true, true, true, false, false),
      (true, true, false, true, false),
    ]
    for item in cases {
      let drawn = AppRootView.offerOnScreen(
        offer, isPastOnboarding: item.past, isAuthenticated: item.pin, isBlocked: item.blocked,
        isCovered: item.covered)
      #expect((drawn != nil) == item.drawn, "\(item)")
    }
  }
}

/// The latest value of a stream, read by a task that runs until the test ends.
private final class Latest<Value: Sendable & Equatable>: Sendable {
  private let cell = StateCell<Value?>(nil)
  private let task: Task<Void, Never>

  init(_ values: AsyncStream<Value>) {
    let cell = cell
    task = Task { for await value in values { cell.value = value } }
  }

  deinit { task.cancel() }

  var value: Value? { cell.value }
}
