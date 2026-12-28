import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxTor

/// The hold of an answered ring.
extension TorControllerTests {
  @Test("an answered ring starts the client awake and opens no port, and its end stops it")
  func ringRunsTheClient() async throws {
    let controller = controller()
    await controller.setDormant(true)
    let warmup = RingTorWarmup(tor: controller, bridges: { TorBridgeChoice() }, isTor: { true })

    await warmup.want(true)
    #expect(await waitUntil { engine.started.count == 1 })
    await warmup.want(false)
    #expect(await waitUntil { controller.status == .off })

    #expect(engine.calls.prefix(2) == ["listener:set", "start"])
    #expect(engine.calls.contains("stop"))
    #expect(!engine.calls.contains("dormant:true") && !engine.calls.contains("openPort"))
  }

  @Test(
    "nothing starts for a level without Tor, nor while the level or the bridges cannot be read",
    arguments: [(false, true, true), (true, false, true), (true, true, false)])
  func ringStartsNothing(isTor: Bool, levelChosen: Bool, readsBridges: Bool) async throws {
    let controller = controller(levelChosen: levelChosen)
    let asked = OSAllocatedUnfairLock(initialState: false)
    let warmup = RingTorWarmup(
      tor: controller,
      bridges: {
        guard readsBridges else { throw CancellationError() }
        return TorBridgeChoice()
      },
      isTor: {
        asked.withLock { $0 = true }
        return isTor
      })

    await warmup.want(true)
    #expect(await waitUntil { asked.withLock { $0 } })
    try await controller.start(hold: .wake)
    await controller.release(.wake)

    #expect(controller.status == .off, "the ring holds no client")
    #expect(engine.started.count == 1)
  }

  @Test("an answered ring that could not start tries again once the phone is unlocked")
  func ringStartsAfterTheUnlock() async throws {
    let controller = controller()
    let reads = OSAllocatedUnfairLock(initialState: 0)
    let warmup = RingTorWarmup(
      tor: controller,
      bridges: {
        guard
          reads.withLock({
            $0 += 1
            return $0
          }) > 1
        else { throw CancellationError() }
        return TorBridgeChoice()
      }, isTor: { true })

    await warmup.want(true)
    #expect(await waitUntil { reads.withLock { $0 } == 1 })
    #expect(engine.started.isEmpty)
    await warmup.phoneUnlocked()

    #expect(await waitUntil { engine.started.count == 1 })
  }

  @Test(
    "a ring starts on the route that worked last and hands its session to the main account; the next session tries direct"
  )
  func ringThenMain() async throws {
    memory.memory = TorBridgeMemory(blockedAt: clock.now - 60_000)
    let controller = controller()

    try await controller.start(hold: .ring)
    #expect(engine.started.first?.bridgeLines == engine.builtinLines)
    try await controller.start(hold: .main)
    await controller.release(.ring)
    #expect(engine.started.count == 1)
    #expect(controller.status != .off)

    await controller.release(.main)
    try await controller.start(hold: .main)
    #expect(engine.started.last?.bridgeLines.isEmpty == true)
  }
}
