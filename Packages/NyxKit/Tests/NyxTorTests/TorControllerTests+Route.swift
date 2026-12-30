import Foundation
import NyxFixtures
import NyxTestSupport
import Testing
import os

@testable import NyxTor

/// The route of the controller: it starts direct, moves down the ladder when a route is judged
/// blocked, and starts again from the top when the network changes. The clock is driven by `tick`.
extension TorControllerTests {
  /// A controller that holds Tor for a whistle, and has been told a route made no progress for
  /// `seconds`.
  private func stalled(
    _ controller: TorController, choice: TorBridgeChoice = TorBridgeChoice(), seconds: Int
  ) async throws {
    try await controller.start(choice: { choice }, hold: .whistles)
    _ = await controller.tick(.seconds(seconds))
  }

  @Test(
    "a direct start that makes no progress moves to Snowflake, keeps every hold and never says off")
  func directStallMovesToSnowflake() async throws {
    let controller = controller()
    let seen = OSAllocatedUnfairLock(initialState: [TorStatus]())
    let stream = controller.statusUpdates()
    let reading = Task { for await status in stream { seen.withLock { $0.append(status) } } }
    defer { reading.cancel() }

    try await stalled(controller, seconds: 41)

    #expect(engine.started.count == 2)
    #expect(engine.started.last?.bridgeLines == engine.builtinLines)
    #expect(transports.started == ["snowflake"])
    #expect(controller.route.via == .snowflake)
    #expect(!seen.withLock { $0 }.dropFirst().contains(.off), "a move published off")
    await controller.release(.whistles)
    #expect(engine.calls.last == "stop", "the hold survived the move")
  }

  @Test("a route lost after it was ready moves on without remembering that a bridge is needed")
  func lostAfterReadyTeachesNothing() async throws {
    memory.memory = nil
    let controller = controller()
    try await controller.start(hold: .whistles)
    engine.emit(.ready)
    _ = await controller.tick(.seconds(1))
    engine.emit(.failed(code: "offline"))

    _ = await controller.tick(.seconds(20))
    #expect(engine.started.count == 1)
    _ = await controller.tick(.seconds(40))

    #expect(engine.started.count == 2)
    #expect(controller.route.via == .snowflake)
    engine.emit(.ready)
    _ = await controller.tick(.seconds(1))
    #expect(memory.memory == nil)
  }

  @Test("with webtunnel lines the bridge is the only route: no direct, no Snowflake")
  func webtunnelReplacesSnowflake() async throws {
    let controller = controller()
    let lines = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)

    try await stalled(controller, choice: TorBridgeChoice(webtunnel: lines), seconds: 41)
    _ = await controller.tick(.seconds(76))

    #expect(transports.started.allSatisfy { $0 == "webtunnel" })
    #expect(engine.started.allSatisfy { $0.bridgeLines == [OnionFixtures.webtunnelLine] })
  }

  @Test(
    "a round in which every route fails starts again with doubled patience and says unreachable")
  func roundDoublesPatience() async throws {
    let controller = controller()

    try await stalled(controller, seconds: 41)
    #expect(!controller.route.unreachable)
    _ = await controller.tick(.seconds(121))

    #expect(controller.route.unreachable)
    #expect(controller.route.via == TorBridgeSetting.none)
    #expect(engine.started.count == 3)
    _ = await controller.tick(.seconds(79))
    #expect(engine.started.count == 3, "patience 2 waits 80 s on direct")
    _ = await controller.tick(.seconds(1))
    #expect(engine.started.count == 4)
  }

  @Test("start with the same choice while an automatic bridge runs changes nothing")
  func sameChoiceKeepsTheRoute() async throws {
    let controller = controller()
    try await stalled(controller, seconds: 41)
    engine.clearCalls()

    try await controller.start(hold: .directory)

    #expect(engine.calls.isEmpty)
    #expect(controller.route.via == .snowflake)
  }

  @Test("a transport that died restarts the session on the same route, not from the top")
  func intactFailureKeepsTheRoute() async throws {
    let controller = controller()
    try await stalled(controller, seconds: 41)
    transports.fail("snowflake")

    try await controller.start(hold: .directory)

    #expect(engine.started.count == 3)
    #expect(controller.route.via == .snowflake)
  }

  @Test("a network change starts again from the top of the ladder once direct may be tried")
  func networkChangeRestarts() async throws {
    let controller = controller()
    try await stalled(controller, seconds: 41)
    engine.emit(.ready)
    _ = await controller.tick(.seconds(1))
    #expect(memory.memory != nil)
    clock.advance(minutes: 11)

    network.change()

    #expect(await waitUntil { engine.started.count == 3 })
    #expect(engine.started.last?.bridgeLines.isEmpty == true)
    // The route is published once the launch ends, after the engine started
    #expect(await waitUntil { controller.route.via == TorBridgeSetting.none })
  }

  @Test("a network change while the client sleeps waits for the wake")
  func networkChangeWaitsForTheWake() async throws {
    let controller = controller()
    try await controller.start(hold: .whistles)
    await controller.setDormant(true)

    network.change()
    try await Task.sleep(for: .milliseconds(100))
    #expect(engine.started.count == 1)
    await controller.setDormant(false)

    #expect(await waitUntil { engine.started.count == 2 })
  }

  @Test("time while the phone is offline does not count, and the route says offline")
  func offlineStopsTheClock() async throws {
    let controller = controller()
    try await controller.start(hold: .whistles)

    network.set(online: false)
    #expect(await waitUntil { controller.route.offline })
    _ = await controller.tick(.seconds(500))

    #expect(engine.started.count == 1)
  }

  @Test("a round the network dropped out of past the first route is not a failed one")
  func interruptedRoundIsNoFailedRound() async throws {
    let controller = controller()
    try await stalled(controller, seconds: 41)
    network.set(online: false)
    #expect(await waitUntil { controller.route.offline })
    network.set(online: true)
    #expect(await waitUntil { !controller.route.offline })

    _ = await controller.tick(.seconds(121))

    #expect(controller.route.via == TorBridgeSetting.none, "the next round started")
    #expect(!controller.route.unreachable)
    // The round after it runs through with the network there
    _ = await controller.tick(.seconds(81))
    _ = await controller.tick(.seconds(241))
    #expect(controller.route.unreachable)
  }

  @Test("a bridge that works is left only by a network change or a cold start, never on a timer")
  func workingBridgeStays() async throws {
    let controller = controller()
    try await stalled(controller, seconds: 41)
    engine.emit(.ready)

    _ = await controller.tick(.seconds(86_400))

    #expect(engine.started.count == 2)
    #expect(controller.route.via == .snowflake)
  }

  @Test("a start reads the choice at the launch, so lines saved after the caller took it are used")
  func choiceReadAtLaunch() async throws {
    memory.memory = TorBridgeMemory(blockedAt: clock.now - 60_000)
    let controller = controller()
    let lines = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)
    let saved = OSAllocatedUnfairLock(initialState: TorBridgeChoice())
    let reader: @Sendable () async throws -> TorBridgeChoice = { saved.withLock { $0 } }

    // The person saves lines while nothing runs, so the reroute does nothing; the start the caller
    // set up before the save is the only thing that can use them
    saved.withLock { $0 = TorBridgeChoice(webtunnel: lines) }
    try await controller.reroute(TorBridgeChoice(webtunnel: lines))
    try await controller.start(choice: reader, hold: .wake)

    #expect(engine.started.first?.bridgeLines == [OnionFixtures.webtunnelLine])
  }

  @Test("a session held only by a wake pass starts on the remembered bridge")
  func wakePassUsesTheMemory() async throws {
    memory.memory = TorBridgeMemory(blockedAt: clock.now - 60_000)
    let controller = controller()

    try await controller.start(hold: .wake)

    #expect(engine.started.first?.bridgeLines == engine.builtinLines)
  }

  @Test("the first start of the process tries direct again, whatever is remembered")
  func coldStartProbesDirect() async throws {
    memory.memory = TorBridgeMemory(blockedAt: clock.now - 60_000)
    let controller = controller()

    try await controller.start(hold: .whistles)

    #expect(engine.started.first?.bridgeLines.isEmpty == true)
  }

  @Test(
    "new lines restart a client that runs direct, and a choice without them restarts one on webtunnel"
  )
  func newLines() async throws {
    let controller = controller()
    let lines = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)
    try await controller.start(hold: .whistles)

    try await controller.reroute(TorBridgeChoice(webtunnel: lines))
    #expect(engine.started.count == 2)
    #expect(engine.started.last?.bridgeLines == [OnionFixtures.webtunnelLine])

    try await controller.reroute(TorBridgeChoice())
    #expect(engine.started.last?.bridgeLines.isEmpty == true, "a new choice starts from direct")
  }

  @Test("a new choice clears the unreachable state and starts the round again")
  func newChoiceResetsTheRound() async throws {
    let controller = controller()
    let lines = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)
    try await stalled(controller, seconds: 41)
    _ = await controller.tick(.seconds(121))
    #expect(controller.route.unreachable)
    #expect(controller.route.via == TorBridgeSetting.none)

    try await controller.reroute(TorBridgeChoice(webtunnel: lines))

    #expect(!controller.route.unreachable)
    #expect(controller.route.via == .webtunnel(lines))
  }

  private func stalledMove(_ controller: TorController, to via: TorBridgeSetting = .snowflake)
    async throws
  {
    _ = await controller.tick(.seconds(41))
    #expect(controller.route.via == via)
  }

  @Test("wipe forgets the memory")
  func wipeForgets() async throws {
    memory.memory = TorBridgeMemory(blockedAt: clock.now)

    await controller().wipe()

    #expect(memory.memory == nil)
  }

  @Test("a round whose client did not start hands its patience to the next start")
  func failedLaunchKeepsTheRound() async throws {
    let controller = controller()
    try await stalled(controller, seconds: 41)
    engine.set(startFailure: TorEngineError(code: "client_init"))

    _ = await controller.tick(.seconds(121))
    #expect(controller.route.via == nil)
    engine.set(startFailure: nil)
    try await controller.start(hold: .directory)

    #expect(controller.route.unreachable)
  }

  @Test("a start queued behind a wipe finds the memory forgotten, and what it learns stays")
  func wipeForgetsUnderTheLock() async throws {
    let controller = controller()
    try await controller.start(hold: .whistles)
    memory.memory = TorBridgeMemory(blockedAt: clock.now)
    let gate = Gate()
    engine.set(wipeGate: gate)
    let wiping = Task { await controller.wipe() }
    #expect(await waitUntil { engine.calls.contains("wipe") })
    let starting = Task { try await controller.start(hold: .whistles) }
    gate.open()
    await wiping.value
    _ = try await starting.value

    #expect(memory.memory == nil)
    #expect(engine.started.count == 2)
  }

  @Test("a network change that settles while the client starts is not lost")
  func changeDuringStartIsKept() async throws {
    let controller = controller()
    let gate = Gate()
    engine.set(startGate: gate)
    let starting = Task { try await controller.start(hold: .whistles) }
    #expect(await waitUntil { engine.calls.contains("start") })

    network.change()
    gate.open()
    _ = try await starting.value

    #expect(await waitUntil { engine.started.count == 2 })
  }

  @Test("a client that sleeps or has no network does not wake the clock, and it comes back")
  func clockRestsWhileAsleep() async throws {
    let ticks = OSAllocatedUnfairLock(initialState: 0)
    let controller = TorController(
      engine: engine, transports: transports, directories: directories,
      onionHosts: OnionFixtures.hosts, portProbe: probe, fileManager: files, memory: memory,
      network: network,
      sleep: { _ in
        ticks.withLock { $0 += 1 }
        try await Task.sleep(for: .milliseconds(5))
      }, now: { [clock] in clock.now })
    try await controller.start(hold: .whistles)
    await controller.setDormant(true)
    try await Task.sleep(for: .milliseconds(100))
    let resting = ticks.withLock { $0 }

    try await Task.sleep(for: .milliseconds(100))
    #expect(ticks.withLock { $0 } == resting)
    await controller.setDormant(false)

    #expect(await waitUntil { ticks.withLock { $0 } > resting })
  }
}
