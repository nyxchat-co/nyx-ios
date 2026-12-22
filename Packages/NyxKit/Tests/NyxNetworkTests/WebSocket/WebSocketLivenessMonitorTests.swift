import Foundation
import Network
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `WebSocketLivenessMonitor` (`docs/protocols/push.md`). The port of nyx-android's
/// `WebSocketLivenessMonitorTest`, with the cases of the end of the background time, which iOS
/// adds.
///
/// The lifecycle and the path monitor are not driven here: the lifecycle and callback methods are
/// called directly, as Android's test does. What matters at this level is what reaches the
/// manager, and when the monitor resolves it at all. The session comes from two state streams the
/// tests set, and the default-network source is a fake that keeps the registered callbacks.
@Suite(.timeLimit(.minutes(1)))
struct WebSocketLivenessMonitorTests {
  private let manager = FakeLivenessTarget()

  /// How many times the monitor resolved its manager.
  private let resolutions = OSAllocatedUnfairLock(initialState: 0)

  private let setupCompleted = StateBroadcast(true)
  private let authenticated = StateBroadcast(false)
  private let lifecycle = FakeAppLifecycle()
  private let network = FakeDefaultNetworkSource()
  private let clock = ManualClock(wallMillis: 0)

  private func monitor() -> WebSocketLivenessMonitor {
    let manager = manager
    let resolutions = resolutions
    let setupCompleted = setupCompleted
    let authenticated = authenticated
    return WebSocketLivenessMonitor(
      manager: {
        resolutions.withLock { $0 += 1 }
        return manager
      },
      isSetupCompleted: { setupCompleted.stream() }, isAuthenticated: { authenticated.stream() },
      lifecycle: lifecycle, network: network, clock: clock, log: RecordingLogSink().log(.websocket))
  }

  /// A started monitor with the session open and the app in the foreground, its manager calls so
  /// far cleared.
  private func monitorInSession() async throws -> WebSocketLivenessMonitor {
    let monitor = monitor()
    monitor.start()
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 1 })
    monitor.onStart()
    manager.clear()
    return monitor
  }

  private func id(_ monitor: WebSocketLivenessMonitor) -> ObjectIdentifier {
    ObjectIdentifier(monitor)
  }

  // MARK: - No session: no manager, no callback

  @Test(
    "start with no session observes the process lifecycle, registers no network callback and resolves no manager"
  )
  func startWithNoSession() async throws {
    // Given - the login screen of a returning user
    let observersBefore = lifecycle.observerCount
    let monitor = monitor()

    // When
    monitor.start()
    try #require(await waitUntil { monitor.sessionChanges == 1 })

    // Then
    #expect(lifecycle.observerCount == observersBefore + 1)
    #expect(network.registrations.isEmpty)
    #expect(network.unregistrations.isEmpty)
    #expect(resolutions.withLock { $0 } == 0)
  }

  @Test("with no session the process hooks and the network callbacks never resolve the manager")
  func noSessionResolvesNothing() async throws {
    // Given
    let monitor = monitor()
    monitor.start()
    try #require(await waitUntil { monitor.sessionChanges == 1 })

    // When - the app comes and goes, and the network changes, before any PIN
    monitor.onStart()
    monitor.onStop()
    monitor.onStart()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: true)
    monitor.defaultNetworkCallback.onLost(101)
    monitor.onBackgroundTimeExpired()

    // Then - the manager, and the database and Navia behind it, were never built
    #expect(resolutions.withLock { $0 } == 0)
    #expect(manager.calls.isEmpty)
  }

  @Test("with setup not completed an authenticated flag alone opens no session")
  func setupNotCompleted() async throws {
    // Given
    setupCompleted.set(false)
    let monitor = monitor()

    // When - both flags are read once the monitor starts
    authenticated.set(true)
    monitor.start()
    try #require(await waitUntil { monitor.sessionChanges == 1 })
    monitor.onStart()

    // Then
    #expect(network.registrations.isEmpty)
    #expect(resolutions.withLock { $0 } == 0)
  }

  // MARK: - Registration follows the session

  @Test("opening the session registers the default-network callback")
  func openingRegisters() async throws {
    // Given
    let monitor = monitor()
    monitor.start()
    try #require(await waitUntil { monitor.sessionChanges == 1 })

    // When
    authenticated.set(true)

    // Then
    #expect(await waitUntil { network.callbacks == [id(monitor)] })
  }

  @Test("closing the session unregisters the callback, and each new session registers it again")
  func eachSessionRegisters() async throws {
    // Given
    let monitor = monitor()
    monitor.start()

    // When - two sessions, each closed by a lock
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 1 })
    authenticated.set(false)
    try #require(await waitUntil { network.unregistrations.count == 1 })
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 2 })
    authenticated.set(false)
    try #require(await waitUntil { network.unregistrations.count == 2 })

    // Then
    #expect(network.registrations == [id(monitor), id(monitor)])
    #expect(network.unregistrations == [id(monitor), id(monitor)])
  }

  @Test("start registers nothing twice however often it is called")
  func startIsIdempotent() async throws {
    // Given
    let monitor = monitor()

    // When
    monitor.start()
    monitor.start()
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 1 })

    // Then
    #expect(network.registrations == [id(monitor)])
    #expect(lifecycle.observerCount == 1)
  }

  @Test(
    "closing the session forgets the network state, so the next session starts from what the platform reports"
  )
  func closingForgetsTheNetwork() async throws {
    // Given - network 101 reported in the foreground, then lost in the background
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.onStop()
    monitor.defaultNetworkCallback.onLost(101)

    // When - the lock closes the session, a late callback arrives, and the next PIN opens one
    authenticated.set(false)
    try #require(await waitUntil { network.unregistrations.count == 1 })
    monitor.defaultNetworkCallback.onAvailable(102)
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 2 })
    manager.clear()
    monitor.onStart()

    // Then - no loss from the old session and nothing from the closed one is replayed
    #expect(manager.calls == [.checkLiveness(backgroundFor: .zero)])
  }

  // MARK: - The foreground check

  @Test("onStart before any onStop in this process asks for a check with no background time")
  func firstOnStart() async throws {
    // Given - a clock that would give any stop a measurable absence
    clock.advance(by: .seconds(1_000))
    let monitor = monitor()
    monitor.start()
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 1 })

    // When - the process comes to the foreground for the first time
    monitor.onStart()

    // Then - the absence is unknown, which the manager treats as long enough to probe
    #expect(manager.calls == [.checkLiveness(backgroundFor: nil)])
  }

  @Test("onStart passes how long the app was in the background")
  func onStartPassesTheAbsence() async throws {
    // Given - the app left the foreground
    let monitor = try await monitorInSession()
    monitor.onStop()

    // When - it comes back 10 s later
    clock.advance(by: .seconds(10))
    monitor.onStart()

    // Then
    #expect(manager.calls == [.checkLiveness(backgroundFor: .seconds(10))])
  }

  // MARK: - Reports in the foreground

  @Test("a new default network is reported by its handle")
  func newDefaultNetwork() async throws {
    // Given
    let monitor = try await monitorInSession()

    // When
    monitor.defaultNetworkCallback.onAvailable(101)

    // Then
    #expect(manager.calls == [.defaultNetworkChanged(101)])
  }

  @Test("losing a network that is not the current default reports nothing")
  func losingAnotherNetwork() async throws {
    // Given - a handover: network 102 became the default while 101 was still up
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onAvailable(102)

    // When - the previous network goes away
    monitor.defaultNetworkCallback.onLost(101)

    // Then - only the two defaults were reported, and no loss
    #expect(manager.calls == [.defaultNetworkChanged(101), .defaultNetworkChanged(102)])
  }

  @Test("losing the current default reports null")
  func losingTheCurrentDefault() async throws {
    // Given
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)

    // When
    monitor.defaultNetworkCallback.onLost(101)

    // Then
    #expect(manager.calls == [.defaultNetworkChanged(101), .defaultNetworkChanged(nil)])
  }

  @Test("the blocked status of the current default is reported as it starts and ends")
  func blockedStatusOfTheDefault() async throws {
    // Given - the default network, reported with the status that follows every onAvailable
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: false)

    // When - the system blocks the app's traffic, and lifts the block again
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: true)
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: false)

    // Then
    #expect(
      manager.calls == [
        .defaultNetworkChanged(101), .defaultNetworkBlockedChanged(false),
        .defaultNetworkBlockedChanged(true), .defaultNetworkBlockedChanged(false),
      ])
  }

  @Test("the blocked status of a network that is not the current default reports nothing")
  func blockedStatusOfAnotherNetwork() async throws {
    // Given - a handover: network 102 became the default while 101 was still up
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onAvailable(102)

    // When - a status for the previous network arrives late
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: true)

    // Then - only the two defaults were reported
    #expect(manager.calls == [.defaultNetworkChanged(101), .defaultNetworkChanged(102)])
  }

  @Test("a blocked status after the default was lost reports nothing")
  func blockedStatusAfterTheLoss() async throws {
    // Given
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onLost(101)

    // When
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: true)

    // Then
    #expect(manager.calls == [.defaultNetworkChanged(101), .defaultNetworkChanged(nil)])
  }

  // MARK: - The background (R6)

  @Test("in the background the network callbacks reach the manager with nothing")
  func backgroundReportsNothing() async throws {
    // Given - a session left in the background
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.onStop()
    manager.clear()

    // When - the network changes, is blocked and is lost while the app is away
    monitor.defaultNetworkCallback.onAvailable(102)
    monitor.defaultNetworkCallback.onBlockedStatusChanged(102, blocked: true)
    monitor.defaultNetworkCallback.onLost(102)

    // Then - nothing that could start a dial
    #expect(manager.calls.isEmpty)
  }

  @Test(
    "at the next onStart the latest network and blocked status are replayed, and then the connection is checked"
  )
  func onStartReplays() async throws {
    // Given - network 101 known in the foreground; in the background 102 took over and the
    // system blocked the app's traffic on it
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.onStop()
    monitor.defaultNetworkCallback.onAvailable(102)
    monitor.defaultNetworkCallback.onBlockedStatusChanged(102, blocked: true)
    manager.clear()

    // When
    monitor.onStart()

    // Then - the manager's dial-pause state is current before the check dials
    #expect(
      manager.calls == [
        .defaultNetworkChanged(102), .defaultNetworkBlockedChanged(true),
        .checkLiveness(backgroundFor: .zero),
      ])
  }

  @Test("a network lost in the foreground and regained in the background is reported at onStart")
  func lostInTheForegroundRegainedInTheBackground() async throws {
    // Given - the loss reached the manager, which paused its dial loop
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onLost(101)
    #expect(manager.calls.contains(.defaultNetworkChanged(nil)))
    monitor.onStop()
    monitor.defaultNetworkCallback.onAvailable(102)
    manager.clear()

    // When
    monitor.onStart()

    // Then - without this report the foreground dial would stay paused
    #expect(
      manager.calls == [.defaultNetworkChanged(102), .checkLiveness(backgroundFor: .zero)])
  }

  @Test(
    "a loss in the background is replayed as a loss, with no blocked status of the network lost")
  func lossInTheBackground() async throws {
    // Given
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.onStop()
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: true)
    monitor.defaultNetworkCallback.onLost(101)
    manager.clear()

    // When
    monitor.onStart()

    // Then
    #expect(
      manager.calls == [.defaultNetworkChanged(nil), .checkLiveness(backgroundFor: .zero)])
  }

  @Test("onStart replays nothing when nothing changed in the background")
  func nothingToReplay() async throws {
    // Given
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.onStop()
    manager.clear()

    // When
    monitor.onStart()

    // Then
    #expect(manager.calls == [.checkLiveness(backgroundFor: .zero)])
  }

  @Test("back in the foreground the callbacks report at once again")
  func backInTheForeground() async throws {
    // Given - a spell in the background
    let monitor = try await monitorInSession()
    monitor.onStop()
    monitor.onStart()
    manager.clear()

    // When
    monitor.defaultNetworkCallback.onAvailable(101)

    // Then
    #expect(manager.calls == [.defaultNetworkChanged(101)])
  }

  // MARK: - The end of the background time (iOS)

  @Test(
    "the end of the background time in a session disconnects once, and the next onStart replays the network and connects"
  )
  func backgroundTimeExpiredDisconnects() async throws {
    // Given - a session left in the background on network 101
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: false)
    monitor.onStop()
    manager.clear()

    // When - the background time runs out, and its end is reported twice
    monitor.onBackgroundTimeExpired()
    monitor.onBackgroundTimeExpired()

    // Then
    #expect(manager.calls == [.disconnect])

    // When - the app returns
    manager.clear()
    monitor.onStart()

    // Then - the disconnect forgot the network, which goes back before the connect
    #expect(manager.calls == [.defaultNetworkChanged(101), .connect])
  }

  @Test("a block on record at the end of the background time is replayed before the connect")
  func backgroundTimeExpiredReplaysTheBlock() async throws {
    // Given - the system blocks the app's traffic on network 101
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.defaultNetworkCallback.onBlockedStatusChanged(101, blocked: true)
    monitor.onStop()
    monitor.onBackgroundTimeExpired()
    manager.clear()

    // When
    monitor.onStart()

    // Then
    #expect(
      manager.calls == [
        .defaultNetworkChanged(101), .defaultNetworkBlockedChanged(true), .connect,
      ])
  }

  @Test("a loss after the end of the background time is replayed as a loss before the connect")
  func lossAfterTheBackgroundTime() async throws {
    // Given
    let monitor = try await monitorInSession()
    monitor.defaultNetworkCallback.onAvailable(101)
    monitor.onStop()
    monitor.onBackgroundTimeExpired()
    monitor.defaultNetworkCallback.onLost(101)
    manager.clear()

    // When
    monitor.onStart()

    // Then
    #expect(manager.calls == [.defaultNetworkChanged(nil), .connect])
  }

  @Test("the end of the background time with no network reported replays none")
  func backgroundTimeExpiredWithNoNetwork() async throws {
    // Given - no default network reported in this session
    let monitor = try await monitorInSession()
    monitor.onStop()
    monitor.onBackgroundTimeExpired()
    manager.clear()

    // When
    monitor.onStart()

    // Then
    #expect(manager.calls == [.connect])
  }

  @Test("the end of the background time in the foreground disconnects nothing")
  func backgroundTimeExpiredInTheForeground() async throws {
    // Given
    let monitor = try await monitorInSession()

    // When - a late expiry, after the app returned
    monitor.onBackgroundTimeExpired()
    monitor.onStop()
    monitor.onStart()

    // Then
    #expect(manager.calls == [.checkLiveness(backgroundFor: .zero)])
  }

  @Test("closing the session forgets a disconnect at the end of the background time")
  func sessionCloseForgetsTheDisconnect() async throws {
    // Given - the background time ran out, then the session closed and the next one opened
    let monitor = try await monitorInSession()
    monitor.onStop()
    monitor.onBackgroundTimeExpired()
    authenticated.set(false)
    try #require(await waitUntil { network.unregistrations.count == 1 })
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 2 })
    manager.clear()

    // When
    monitor.onStart()

    // Then - the new session's own connect owns the socket
    #expect(manager.calls == [.checkLiveness(backgroundFor: .zero)])
  }

  // MARK: - The lifecycle source

  @Test("the lifecycle source's events reach onStart, onStop and the end of the background time")
  func lifecycleSourceDrivesTheMonitor() async throws {
    // Given
    let monitor = monitor()
    monitor.start()
    authenticated.set(true)
    try #require(await waitUntil { network.registrations.count == 1 })
    #expect(!monitor.isInForeground)

    // When / Then
    lifecycle.report(.start)
    #expect(monitor.isInForeground)
    #expect(manager.calls == [.checkLiveness(backgroundFor: nil)])

    lifecycle.report(.stop)
    #expect(!monitor.isInForeground)
    lifecycle.report(.backgroundTimeExpired)
    #expect(manager.calls == [.checkLiveness(backgroundFor: nil), .disconnect])

    lifecycle.report(.start)
    #expect(manager.calls == [.checkLiveness(backgroundFor: nil), .disconnect, .connect])
  }
}

/// `DefaultNetworkTracker`: the default-network reports nyx-android's `ConnectivityManager` makes,
/// made from the successive paths of an `NWPathMonitor`.
@Suite
struct DefaultNetworkTrackerTests {
  private static let wifi = usable(DefaultNetworkIdentity(interface: "en0", index: 14, type: .wifi))
  private static let cellular = usable(
    DefaultNetworkIdentity(interface: "pdp_ip0", index: 3, type: .cellular))
  private static let withheld = DefaultPathReading(usable: false, blocked: true, network: nil)
  private static let none = DefaultPathReading(usable: false, blocked: false, network: nil)

  private static let homeRouter = NWEndpoint.hostPort(host: "192.168.1.1", port: 0)
  private static let officeRouter = NWEndpoint.hostPort(host: "10.0.0.1", port: 0)
  private static let homeRouterV6 = NWEndpoint.hostPort(host: "fe80::1", port: 0)

  private static func usable(_ network: DefaultNetworkIdentity) -> DefaultPathReading {
    DefaultPathReading(usable: true, blocked: false, network: network)
  }

  private static func wifi(gateways: Set<NWEndpoint>) -> DefaultPathReading {
    usable(DefaultNetworkIdentity(interface: "en0", index: 14, type: .wifi, gateways: gateways))
  }

  @Test("a first usable path is a new default network, reported with its blocked status")
  func firstUsablePath() {
    var tracker = DefaultNetworkTracker()

    #expect(tracker.update(Self.wifi) == [.available(1), .blockedStatusChanged(1, blocked: false)])
    #expect(tracker.current == 1)
  }

  @Test("a usable path over the same interface reports nothing")
  func sameInterface() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi)

    #expect(tracker.update(Self.wifi).isEmpty)
  }

  @Test(
    "a usable path over another interface is a new default network, with no loss of the old one")
  func handover() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi)

    #expect(
      tracker.update(Self.cellular) == [.available(2), .blockedStatusChanged(2, blocked: false)])
  }

  @Test(
    "a withheld path blocks the current network once, and a usable path over its interface lifts the block"
  )
  func blockAndUnblock() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.cellular)

    #expect(tracker.update(Self.withheld) == [.blockedStatusChanged(1, blocked: true)])
    #expect(tracker.update(Self.withheld).isEmpty)
    #expect(tracker.update(Self.cellular) == [.blockedStatusChanged(1, blocked: false)])
  }

  @Test("a withheld path with no current network is a new default network that is blocked")
  func withheldFirst() {
    var tracker = DefaultNetworkTracker()

    #expect(
      tracker.update(Self.withheld) == [.available(1), .blockedStatusChanged(1, blocked: true)])
  }

  @Test("an unusable path that is not withheld loses the current network, once")
  func loss() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi)

    #expect(tracker.update(Self.none) == [.lost(1)])
    #expect(tracker.update(Self.none).isEmpty)
    #expect(tracker.current == nil)
  }

  @Test("a usable path over the same interface through another gateway is a new default network")
  func otherGatewaySameInterface() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi(gateways: [Self.homeRouter]))

    #expect(
      tracker.update(Self.wifi(gateways: [Self.officeRouter]))
        == [.available(2), .blockedStatusChanged(2, blocked: false)])
    #expect(tracker.current == 2)
  }

  @Test("a usable path over the same interface through the same gateway reports nothing")
  func sameGatewaySameInterface() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi(gateways: [Self.homeRouter]))

    #expect(tracker.update(Self.wifi(gateways: [Self.homeRouter])).isEmpty)
    #expect(tracker.current == 1)
  }

  @Test(
    "a gateway coming up beside the current one, or none reported for a while, is the same network")
  func gatewaysOverlapOrMissing() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi(gateways: [Self.homeRouter]))

    #expect(tracker.update(Self.wifi(gateways: [Self.homeRouter, Self.homeRouterV6])).isEmpty)
    #expect(tracker.update(Self.wifi(gateways: [])).isEmpty)
    #expect(tracker.update(Self.wifi(gateways: [Self.homeRouterV6])).isEmpty)
    #expect(tracker.current == 1)
  }

  @Test("a path that briefly reports no gateway does not hide a move to another gateway")
  func moveThroughNoGateway() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi(gateways: [Self.homeRouter]))

    #expect(tracker.update(Self.wifi(gateways: [])).isEmpty)
    #expect(
      tracker.update(Self.wifi(gateways: [Self.officeRouter]))
        == [.available(2), .blockedStatusChanged(2, blocked: false)])
  }

  @Test("the same interface name with another index or type is a new default network")
  func otherIndexOrType() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi)

    #expect(
      tracker.update(Self.usable(DefaultNetworkIdentity(interface: "en0", index: 15, type: .wifi)))
        == [.available(2), .blockedStatusChanged(2, blocked: false)])
    #expect(
      tracker.update(
        Self.usable(DefaultNetworkIdentity(interface: "en0", index: 15, type: .wiredEthernet)))
        == [.available(3), .blockedStatusChanged(3, blocked: false)])
  }

  @Test("a withheld path keeps the network it blocks, and the same gateway lifts the block")
  func blockAndUnblockWithGateway() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi(gateways: [Self.homeRouter]))

    #expect(tracker.update(Self.withheld) == [.blockedStatusChanged(1, blocked: true)])
    #expect(
      tracker.update(Self.wifi(gateways: [Self.homeRouter]))
        == [.blockedStatusChanged(1, blocked: false)])
  }

  @Test("reset forgets the current network, and a handle is never reused")
  func reset() {
    var tracker = DefaultNetworkTracker()
    _ = tracker.update(Self.wifi)

    tracker.reset()

    #expect(tracker.current == nil)
    #expect(tracker.update(Self.wifi) == [.available(2), .blockedStatusChanged(2, blocked: false)])
  }
}
