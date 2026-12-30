import Foundation
import NyxFixtures
import NyxOnion
import NyxTestSupport
import Testing

@testable import NyxTor

/// `TorController`: the state machine of the Tor client, the bridge setup it hands to navia-tor,
/// and what it leaves behind when a start fails, is cancelled, stopped or wiped. The native client
/// and the pluggable transports are fakes (`FakeTorEngine`, `FakeBridgeTransports`). The port of
/// nyx-android's `TorControllerTest`, with the cases the actor and the file protection add.
@Suite(.timeLimit(.minutes(2)), .serialized)
final class TorControllerTests: @unchecked Sendable {
  private let folder: URL
  let engine = FakeTorEngine()
  let transports = FakeBridgeTransports()
  let probe = FakePortProbe()
  let files = RecordingFileManager()
  let memory = FakeBridgeMemory()
  let network = FakeTorNetwork()
  let clock = FakeNow()

  init() throws {
    folder = FileManager.default.temporaryDirectory
      .appending(path: "TorControllerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  let screen = UUID()

  var directories: TorDirectories { .under(folder) }

  func controller(hosts: OnionHosts = OnionFixtures.hosts, levelChosen: Bool = true)
    -> TorController
  {
    TorController(
      engine: engine, transports: transports, directories: directories, onionHosts: hosts,
      portProbe: probe, fileManager: files, memory: memory, network: network,
      levelChosen: { levelChosen },
      // The clock of the route is driven by `tick`, so the controller's own never fires
      sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, now: { [clock] in clock.now })
  }

  /// Starts a session that is on a bridge at once: a wake pass, which uses the remembered route.
  @discardableResult
  func startOnBridge(
    _ controller: TorController, choice: TorBridgeChoice = TorBridgeChoice()
  ) async throws -> TorStatus {
    memory.memory = TorBridgeMemory(blockedAt: clock.now)
    return try await controller.start(choice: { choice }, hold: .wake)
  }

  func writeStateFiles() throws {
    let state = directories.state.appending(path: "consensus")
    let cache = directories.cache.appending(path: "microdescs")
    for (file, text) in [(state, "state"), (cache, "cache")] {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }
  }

  func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  // MARK: What building it does

  @Test("building the controller starts nothing and touches neither the engine nor the disk")
  func buildingStartsNothing() {
    let controller = controller()

    #expect(controller.status == .off)
    #expect(engine.calls.isEmpty)
    #expect(transports.started.isEmpty)
    #expect(!exists(directories.root))
    #expect(files.requests.isEmpty)
  }

  // MARK: Start, bootstrap, ready

  @Test(
    "start gives the client its directories and the baked onion hosts, then follows it from bootstrapping to ready"
  )
  func startFollowsTheClient() async throws {
    let controller = controller()

    let afterStart = try await controller.start()

    #expect(afterStart == .bootstrapping(percent: 0))
    let config = try #require(engine.started.first)
    #expect(engine.started.count == 1)
    #expect(config.stateDir.hasSuffix("/tor/state"))
    #expect(config.stateDir == directories.statePath)
    #expect(config.cacheDir == directories.cachePath)
    #expect(config.onionHosts == [OnionFixtures.live, OnionFixtures.spare])
    #expect(config.bridgeLines.isEmpty)
    #expect(config.endpoints.isEmpty)

    engine.emit(.bootstrapping(percent: 45))
    #expect(controller.status == .bootstrapping(percent: 45))
    engine.emit(.ready)
    #expect(controller.status == .ready)
  }

  @Test("with no privacy level chosen only a wake pass starts, and a refused start leaves nothing")
  func startWaitsForTheLevel() async throws {
    let controller = controller(levelChosen: false)

    for hold in [TorHold.whistles, .mailboxes, .main, .directory, nil] {
      await #expect(throws: TorLevelNotChosenError.self) {
        try await controller.start(hold: hold)
      }
    }
    #expect(engine.started.isEmpty)
    #expect(controller.status == .off)

    try await controller.start(hold: .wake)
    #expect(engine.started.count == 1)
  }

  @Test("the status stream gives the status now and then each change, newest last")
  func statusStream() async throws {
    let controller = controller()
    var seen: [TorStatus] = []
    let stream = controller.statusUpdates()
    try await controller.start()
    engine.emit(.bootstrapping(percent: 45))
    engine.emit(.ready)

    for await status in stream {
      seen.append(status)
      if status == .ready { break }
    }

    #expect(seen.last == .ready)
    let allowed: Set<TorStatus> = [
      .off, .bootstrapping(percent: 0), .bootstrapping(percent: 45), .ready,
    ]
    #expect(Set(seen).isSubset(of: allowed))
    // A reader that is behind sees the newest, so the first value it reads is one of the stream's, never a later one
    #expect(seen.first != .ready || seen.count == 1)
  }

  @Test("a second reader of the stream starts from the status as it stands")
  func lateReader() async throws {
    let controller = controller()
    try await controller.start()
    engine.emit(.ready)

    var first: TorStatus?
    for await status in controller.statusUpdates() {
      first = status
      break
    }

    #expect(first == .ready)
  }

  @Test(
    "the listener is set before the client starts, and its first off does not replace bootstrapping"
  )
  func listenerFirst() async throws {
    let controller = controller()

    try await controller.start()

    #expect(engine.calls == ["listener:set", "start"])
    #expect(controller.status == .bootstrapping(percent: 0))
  }

  @Test("a stall shows as failed and a recovery shows as ready again")
  func stallAndRecovery() async throws {
    let controller = controller()
    try await controller.start()

    engine.emit(.failed(code: "offline"))
    #expect(controller.status == .failed(code: "offline"))
    engine.emit(.bootstrapping(percent: 10))
    engine.emit(.ready)

    #expect(controller.status == .ready)
  }

  @Test("an event from two native threads at once is applied in the order the hub took them")
  func eventsFromManyThreads() async throws {
    let controller = controller()
    try await controller.start()

    await withTaskGroup(of: Void.self) { group in
      for percent in 1...50 {
        group.addTask { self.engine.emit(.bootstrapping(percent: percent)) }
      }
    }
    engine.emit(.ready)

    #expect(controller.status == .ready)
  }

  @Test("start again with the same bridges does nothing")
  func startAgainSameBridges() async throws {
    let controller = controller()
    try await controller.start()
    engine.emit(.ready)
    engine.clearCalls()

    let status = try await controller.start()

    #expect(status == .ready)
    #expect(engine.calls.isEmpty)
  }

  @Test("a build with no onion host never starts the engine")
  func noOnionHosts() async throws {
    let controller = controller(hosts: .none)

    let status = try await controller.start()

    #expect(status == .failed(code: "no_onion_hosts"))
    #expect(engine.calls.isEmpty)
    #expect(!exists(directories.root))
  }

  // MARK: Failures

  @Test("a start the engine refuses is failed with its code and leaves no listener")
  func refusedStart() async throws {
    let controller = controller()
    engine.set(startFailure: TorEngineError(code: "client_init"))

    let status = try await controller.start()

    #expect(status == .failed(code: "client_init"))
    #expect(controller.status == .failed(code: "client_init"))
    #expect(controller.route.via == nil)
    #expect(engine.listener == nil)
    await #expect(throws: TorNotRunningError.self) {
      try await controller.openPort(isolationKey: "k")
    }
  }

  @Test("after a failed start the next start runs")
  func startAfterFailure() async throws {
    let controller = controller()
    engine.set(startFailure: TorEngineError(code: "client_init"))
    try await controller.start()
    engine.set(startFailure: nil)

    let status = try await controller.start()

    #expect(status == .bootstrapping(percent: 0))
    #expect(engine.started.count == 1)
  }

  @Test("a failed start with a transport running stops the transport")
  func failedStartStopsTransport() async throws {
    let controller = controller()
    engine.set(startFailure: TorEngineError(code: "invalid_bridge_line"))

    try await startOnBridge(controller)

    #expect(transports.started == ["snowflake"])
    #expect(transports.stopAllCalls == 1)
  }

  @Test("a transport that does not start fails the start before the engine is touched")
  func transportFailure() async throws {
    let controller = controller()
    transports.set(failure: BridgeTransportError(code: "listen_failed"))

    let status = try await startOnBridge(controller)

    #expect(status == .failed(code: "listen_failed"))
    #expect(!engine.calls.contains("start"))
    #expect(engine.listener == nil)
  }

  @Test("a state directory that cannot be made fails the start with state_io, the engine untouched")
  func stateDirectoryFailure() async throws {
    // A file where the Tor directory has to go
    try Data("x".utf8).write(to: directories.root)
    let controller = controller()

    let status = try await controller.start()

    #expect(status == .failed(code: "state_io"))
    #expect(engine.calls.isEmpty)
  }

  @Test("a start cancelled while the client starts leaves nothing running")
  func cancelledStart() async throws {
    let controller = controller()
    let gate = Gate()
    engine.set(startGate: gate)
    let starting = Task { try await startOnBridge(controller) }
    #expect(await waitUntil { engine.calls.contains("start") })

    starting.cancel()
    gate.open()
    await #expect(throws: CancellationError.self) { try await starting.value }

    #expect(controller.status == .off)
    #expect(engine.listener == nil)
    #expect(transports.stopAllCalls == 1)
    // The client the native call started anyway is stopped
    #expect(engine.calls == ["listener:set", "start", "listener:null", "stop"])
    await #expect(throws: TorNotRunningError.self) {
      try await controller.openPort(isolationKey: "k")
    }

    // and the controller is usable again
    engine.set(startGate: nil)
    #expect(try await controller.start() == .bootstrapping(percent: 0))
  }

  @Test("a start cancelled while a transport starts leaves no transport running")
  func cancelledDuringTransport() async throws {
    let controller = controller()
    let starting = Task {
      // Cancelled before it begins: the first check after the transport started ends it
      try await startOnBridge(controller)
    }
    starting.cancel()

    await #expect(throws: CancellationError.self) { try await starting.value }

    #expect(controller.status == .off)
    #expect(engine.listener == nil)
    #expect(!engine.calls.contains("start"))
  }

  // MARK: Bridges

  @Test(
    "snowflake hands the built-in lines and the transport's port to the client, the transport first"
  )
  func snowflake() async throws {
    let controller = controller()

    try await startOnBridge(controller)

    #expect(transports.started == ["snowflake"])
    let config = try #require(engine.started.first)
    #expect(config.bridgeLines == engine.builtinLines)
    #expect(config.endpoints == [BridgeEndpoint(transport: "snowflake", port: 51000)])
  }

  @Test("webtunnel hands the pasted lines and the transport's port to the client")
  func webtunnel() async throws {
    let controller = controller()
    let setting = try TorBridgeSetting.Webtunnel.parse("\n  \(OnionFixtures.webtunnelLine)  \n")

    try await startOnBridge(controller, choice: TorBridgeChoice(webtunnel: setting))

    #expect(transports.started == ["webtunnel"])
    let config = try #require(engine.started.first)
    #expect(config.bridgeLines == [OnionFixtures.webtunnelLine])
    #expect(config.endpoints == [BridgeEndpoint(transport: "webtunnel", port: 51000)])
  }

  @Test("no bridges starts no transport")
  func noBridges() async throws {
    let controller = controller()

    try await controller.start()

    #expect(transports.started.isEmpty)
  }

  @Test("a new choice that the route does not allow stops the client and start it again with them")
  func newBridgesRestart() async throws {
    let controller = controller()
    let lines = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)
    try await startOnBridge(controller)
    let firstPort = try await controller.openPort(isolationKey: "directory")

    try await controller.reroute(TorBridgeChoice(webtunnel: lines))

    #expect(engine.started.count == 2)
    #expect(engine.started.last?.endpoints.map(\.transport) == ["webtunnel"])
    #expect(
      engine.calls == [
        "listener:set", "start", "openPort", "listener:null", "stop", "listener:set", "start",
      ])
    #expect(!controller.isCurrent(firstPort), "a port of the ended session is still current")
  }

  // MARK: The foreground check

  @Test("start again with the same bridges and a transport that runs does not restart")
  func startAgainTransportRunning() async throws {
    let controller = controller()
    try await startOnBridge(controller)
    engine.clearCalls()

    try await startOnBridge(controller)

    #expect(transports.stateReads == ["snowflake"])
    #expect(engine.calls.isEmpty)
    #expect(transports.started == ["snowflake"])
  }

  @Test("start again with no bridges reads no transport state")
  func startAgainNoBridges() async throws {
    let controller = controller()
    try await controller.start()

    try await controller.start()

    #expect(transports.stateReads.isEmpty)
  }

  @Test(
    "a transport whose listener died while the app was away restarts the session with a new transport port"
  )
  func failedTransportRestarts() async throws {
    let controller = controller()
    try await startOnBridge(controller)
    let port = try await controller.openPort(isolationKey: "whistle-1")
    await controller.setDormant(true)
    await controller.setDormant(false)
    transports.fail("snowflake")
    engine.clearCalls()

    try await startOnBridge(controller)

    #expect(engine.calls == ["listener:null", "stop", "listener:set", "start"])
    #expect(transports.stopAllCalls == 1)
    #expect(transports.started == ["snowflake", "snowflake"])
    #expect(engine.started.last?.endpoints == [BridgeEndpoint(transport: "snowflake", port: 51001)])
    #expect(!controller.isCurrent(port), "a port of the dead session is still current")
    let again = try await controller.openPort(isolationKey: "whistle-1")
    #expect(controller.isCurrent(again))
  }

  @Test("a webtunnel transport that failed restarts the session too")
  func failedWebtunnelRestarts() async throws {
    let controller = controller()
    let setting = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)
    try await startOnBridge(controller, choice: TorBridgeChoice(webtunnel: setting))
    transports.fail("webtunnel")

    try await startOnBridge(controller, choice: TorBridgeChoice(webtunnel: setting))

    #expect(engine.started.count == 2)
    #expect(transports.started == ["webtunnel", "webtunnel"])
  }

  @Test("an open port that refuses a connection restarts the session")
  func deadPortRestarts() async throws {
    let controller = controller()
    try await controller.start()
    let port = try await controller.openPort(isolationKey: "whistle-1")
    _ = try await controller.openPort(isolationKey: "whistle-2")
    probe.refuse(port.number)

    try await controller.start()

    #expect(engine.started.count == 2)
    #expect(engine.calls.filter { $0 == "stop" }.count == 1)
    #expect(!controller.isCurrent(port))
  }

  @Test("open ports that answer leave the session as it is, and each is asked")
  func livePortsStay() async throws {
    let controller = controller()
    try await controller.start()
    let first = try await controller.openPort(isolationKey: "whistle-1")
    let second = try await controller.openPort(isolationKey: "whistle-2")
    _ = try await controller.openPort(isolationKey: "whistle-1")
    engine.clearCalls()

    try await controller.start()

    #expect(Set(probe.probed) == [first.number, second.number])
    #expect(probe.probed.count == 2, "a key opened twice is one port")
    #expect(engine.calls.isEmpty)
    #expect(controller.isCurrent(first))
  }

  @Test("a port given back while it was asked does not restart the session")
  func portReleasedDuringTheProbe() async throws {
    let controller = controller()
    try await controller.start()
    let port = try await controller.openPort(isolationKey: "whistle-1")
    probe.refuse(port.number)
    probe.whileProbing { controller.closePort(isolationKey: "whistle-1") }
    engine.clearCalls()

    try await controller.start()

    #expect(probe.probed == [port.number])
    #expect(!engine.calls.contains("start"))
    #expect(controller.isCurrent(port))
  }

  @Test("a closed port is not asked, so one that is gone cannot restart the session")
  func closedPortNotProbed() async throws {
    let controller = controller()
    try await controller.start()
    let port = try await controller.openPort(isolationKey: "whistle-1")
    controller.closePort(isolationKey: "whistle-1")
    probe.refuse(port.number)
    engine.clearCalls()

    try await controller.start()

    #expect(probe.probed.isEmpty)
    #expect(engine.calls.isEmpty)
  }

  @Test("the ports of an ended session are not asked in the next one")
  func portsEndWithTheSession() async throws {
    let controller = controller()
    try await controller.start()
    let old = try await controller.openPort(isolationKey: "whistle-1")
    await controller.stop()
    probe.refuse(old.number)
    try await controller.start()

    try await controller.start()

    #expect(probe.probed.isEmpty)
    #expect(engine.started.count == 2)
  }

  // MARK: Stop

  @Test(
    "stop ends the session, removes the listener, closes the transports and ignores a late event")
  func stopEndsTheSession() async throws {
    let controller = controller()
    try await startOnBridge(controller)
    let late = try #require(engine.listener)

    await controller.stop()

    #expect(controller.status == .off)
    #expect(engine.calls.contains("stop"))
    #expect(engine.listener == nil)
    #expect(transports.stopAllCalls == 1)
    late(.ready)
    #expect(controller.status == .off)
  }

  @Test("stop keeps the state files")
  func stopKeepsState() async throws {
    let controller = controller()
    try await controller.start()
    try writeStateFiles()

    await controller.stop()

    #expect(exists(directories.state.appending(path: "consensus")))
  }

  @Test("stop with nothing running does nothing")
  func stopWithNothing() async {
    let controller = controller()

    await controller.stop()

    #expect(engine.calls.isEmpty)
    #expect(transports.stopAllCalls == 0)
  }
}
