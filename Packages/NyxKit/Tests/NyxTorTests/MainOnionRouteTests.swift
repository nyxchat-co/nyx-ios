import Foundation
import NyxFixtures
import NyxFoundation
import NyxOnion
import NyxTestSupport
import Testing
import os

@testable import NyxTor

/// `MainOnionRoute`: the hold, the two isolated keys and what ends them. The port of nyx-android's
/// `MainOnionRouteTest`.
@Suite(.timeLimit(.minutes(1)))
struct MainOnionRouteTests {
  /// A `MainTor` that records what the route asks of it, with the status the test sets and a start
  /// that can wait for a gate.
  private final class FakeMainTor: MainTor {
    private let state = OSAllocatedUnfairLock(
      initialState: (
        calls: [String](), holds: Set<TorHold>(), startGate: Gate?.none,
        statuses: [AsyncStream<TorStatus>.Continuation](), status: TorStatus.off
      ))

    var calls: [String] { state.withLock { $0.calls } }
    var holds: Set<TorHold> { state.withLock { $0.holds } }
    var status: TorStatus { state.withLock { $0.status } }
    var route: TorRoute { TorRoute(via: TorBridgeSetting.none) }

    func holdStart(at gate: Gate) { state.withLock { $0.startGate = gate } }

    func become(_ status: TorStatus) {
      state.withLock { state in
        state.status = status
        for continuation in state.statuses { continuation.yield(status) }
      }
    }

    func statusUpdates() -> AsyncStream<TorStatus> {
      let (stream, continuation) = AsyncStream.makeStream(of: TorStatus.self)
      state.withLock { state in
        state.statuses.append(continuation)
        continuation.yield(state.status)
      }
      return stream
    }

    func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
      -> TorStatus
    {
      let choice = try await choice()
      let gate = state.withLock { state in
        state.calls.append("start:\(choice)")
        if let hold { state.holds.insert(hold) }
        return state.startGate
      }
      await gate?.wait()
      try Task.checkCancellation()
      return status
    }

    func release(_ hold: TorHold) async {
      state.withLock { state in
        state.calls.append("release")
        state.holds.remove(hold)
      }
    }

    func setDormant(_ dormant: Bool) async {
      state.withLock { $0.calls.append("dormant:\(dormant)") }
    }
  }

  private let tor = FakeMainTor()
  private let ports = FakePorts(port: 4_000)
  private let clock = TestClock()
  private let bridgeReads = OSAllocatedUnfairLock(initialState: 0)

  private func route(hosts: OnionHosts = OnionFixtures.hosts) -> MainOnionRoute {
    let reads = bridgeReads
    return MainOnionRoute(
      tor: tor,
      bridges: {
        reads.withLock { $0 += 1 }
        return TorBridgeChoice()
      },
      torHttp: TorHttp(ports: ports, onionHosts: hosts), onionHosts: hosts, clock: clock,
      log: NyxLog(.tor))
  }

  /// Runs `ready` of `route` with Tor already ready.
  private func readyRoute() async -> MainOnionRoute {
    let route = route()
    tor.become(.ready)
    #expect(await route.awaitReady(wait: .seconds(30)))
    return route
  }

  @Test(
    "a dial holds Tor for the main account, starts it awake with the saved bridges and waits for ready"
  )
  func dialHoldsAndStarts() async throws {
    let route = route()
    let dial = Task { await route.awaitReady(wait: .seconds(30)) }
    try #require(await waitUntil { tor.calls.contains("dormant:false") })

    tor.become(.bootstrapping(percent: 40))
    tor.become(.ready)

    #expect(await dial.value)
    #expect(tor.calls == ["start:TorBridgeChoice(lines=0)", "dormant:false"])
    #expect(tor.holds == [.main])
  }

  @Test("Tor that is not ready in time gives no dial and keeps the hold for the next try")
  func notReadyKeepsTheHold() async throws {
    let route = route()
    let dial = Task { await route.awaitReady(wait: .seconds(30)) }
    try #require(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(30))

    #expect(await !dial.value)
    #expect(tor.holds == [.main])
  }

  @Test("a build with no onion address starts nothing and is never ready")
  func noOnionHost() async {
    tor.become(.ready)

    #expect(await !route(hosts: .none).awaitReady(wait: .seconds(30)))
    #expect(tor.calls.isEmpty)
  }

  @Test(
    "a dial whose caller is cancelled takes no hold, and gives back one taken while it was cancelled"
  )
  func cancelledDialTakesNoHold() async throws {
    let route = route()
    let gate = Gate()
    tor.holdStart(at: gate)
    let dial = Task { await route.awaitReady(wait: .seconds(30)) }
    try #require(await waitUntil { tor.holds == [.main] })

    dial.cancel()
    gate.open()

    #expect(await !dial.value)
    #expect(tor.holds.isEmpty)
    let before = Task { await route.awaitReady(wait: .seconds(30)) }
    before.cancel()
    #expect(await !before.value)
    #expect(tor.holds.isEmpty)
  }

  @Test(
    "the socket's session is on the socket key, and the next dial's ends it; a blob call has its own key"
  )
  func keys() async throws {
    let route = await readyRoute()

    _ = try await route.socketSession(observer: NoObserver())
    _ = try await route.socketSession(observer: NoObserver())
    _ = try await route.blobSession()

    #expect(
      ports.opened == [MainOnionRoute.keySocket, MainOnionRoute.keySocket, MainOnionRoute.keyBlob])
  }

  @Test("after two dials that did not authenticate, the next one gets a new port")
  func newPortAfterTwoFailures() async throws {
    let route = await readyRoute()

    _ = try await route.socketSession(observer: NoObserver())
    _ = try await route.socketSession(observer: NoObserver())
    #expect(ports.closed.isEmpty)
    _ = try await route.socketSession(observer: NoObserver())

    #expect(ports.closed == [MainOnionRoute.keySocket])
  }

  @Test("a dial that authenticated starts the count of failures again")
  func authenticationKeepsThePort() async throws {
    let route = await readyRoute()

    _ = try await route.socketSession(observer: NoObserver())
    _ = try await route.socketSession(observer: NoObserver())
    route.socketAuthenticated()
    _ = try await route.socketSession(observer: NoObserver())
    _ = try await route.socketSession(observer: NoObserver())

    #expect(ports.closed.isEmpty)
  }

  @Test("a caller's own key opens its own port and gives only that port back")
  func isolatedKey() async throws {
    let route = await readyRoute()

    _ = try await route.session(isolatedBy: "nyx-gcall-room")
    route.release(isolatedBy: "nyx-gcall-room")

    #expect(ports.opened == ["nyx-gcall-room"])
    #expect(ports.closed == ["nyx-gcall-room"])
    #expect(!ports.opened.contains(MainOnionRoute.keyBlob))
  }

  @Test("turning the route off gives back both keys and the hold")
  func releaseGivesBack() async throws {
    let route = await readyRoute()
    _ = try await route.socketSession(observer: NoObserver())

    await route.release()

    #expect(Set(ports.closed) == [MainOnionRoute.keySocket, MainOnionRoute.keyBlob])
    #expect(tor.holds.isEmpty)
    #expect(tor.calls.last == "release")
  }

  @Test("a session that ends gives it all back, and the next dial holds Tor again")
  func endSession() async throws {
    let route = await readyRoute()

    route.endSession()
    try #require(await waitUntil { tor.holds.isEmpty })

    #expect(Set(ports.closed) == [MainOnionRoute.keySocket, MainOnionRoute.keyBlob])
    #expect(await route.awaitReady(wait: .seconds(30)))
    #expect(tor.holds == [.main])
  }

  @Test("a dial that began after the session ended keeps the hold")
  func dialAfterEndSessionKeepsTheHold() async throws {
    let route = route()
    let gate = Gate()
    tor.holdStart(at: gate)
    tor.become(.ready)
    let first = Task { await route.awaitReady(wait: .seconds(30)) }
    try #require(await waitUntil { tor.holds == [.main] })
    let second = Task { await route.awaitReady(wait: .seconds(30)) }
    // The bridges are read under the lifecycle lock now, so the second dial shows nothing until it
    // holds the lock: give it the moment it takes to queue behind the first
    try await Task.sleep(for: .milliseconds(200))

    // The ending queues behind the second dial, which takes the hold up before it runs
    route.endSession()
    gate.open()

    #expect(await first.value)
    #expect(await second.value)
    // Queued behind the ending, so it is done once this dial is ready
    #expect(await route.awaitReady(wait: .seconds(30)))
    #expect(tor.holds == [.main])
    #expect(!tor.calls.contains("release"))
    #expect(ports.closed.isEmpty)
  }

  @Test("ending a session that never held Tor does nothing")
  func endSessionWithoutHold() async {
    route().endSession()
    await route().release()

    #expect(tor.calls.isEmpty)
    #expect(ports.closed.isEmpty)
  }

  private struct NoObserver: TorWebSocketObserver {
    func opened(_ task: URLSessionTask) {}
    func closed(_ task: URLSessionTask, code: Int, reason: Data?) {}
    func completed(_ task: URLSessionTask, error: (any Error)?) {}
  }
}
