import Foundation
import NyxFixtures
import NyxFoundation
import NyxOnion
import NyxTestSupport
import Testing

@testable import NyxTor

/// The tests of `TorControllerTests` on wipe; dormant; ports; what the logs and the config print; where the files are and who may read them; holds; the SOCKS login.
extension TorControllerTests {
  // MARK: Wipe

  @Test("wipe ends a running session and deletes the state and cache")
  func wipeRunning() async throws {
    let controller = controller()
    try await startOnBridge(controller)
    try writeStateFiles()

    await controller.wipe()

    #expect(controller.status == .off)
    #expect(engine.calls.contains("wipe"))
    #expect(!engine.calls.contains("stop"))
    #expect(transports.stopAllCalls == 1)
    #expect(!exists(directories.root), "the Tor directory is still there")
  }

  @Test("wipe in a process that never started Tor wipes the directories it finds")
  func wipeNeverStarted() async throws {
    let controller = controller()
    try writeStateFiles()

    await controller.wipe()

    #expect(engine.calls == ["wipePaths"])
    #expect(!exists(directories.root))
  }

  @Test("wipe with no Tor directory and no session loads nothing")
  func wipeNothing() async {
    let controller = controller()

    await controller.wipe()

    #expect(engine.calls.isEmpty)
    #expect(controller.status == .off)
  }

  @Test("wipe deletes the directories itself when the engine fails to")
  func wipeBackstop() async throws {
    let controller = controller()
    try await controller.start()
    try writeStateFiles()
    engine.set(wipeFailure: TorEngineError(code: "state_io"))

    await controller.wipe()

    #expect(controller.status == .off)
    #expect(!exists(directories.root))
  }

  @Test("wipe called twice is the same as once, and a wipe then a start makes the directory again")
  func wipeTwice() async throws {
    let controller = controller()
    try await controller.start()
    try writeStateFiles()

    await controller.wipe()
    await controller.wipe()

    #expect(controller.status == .off)
    #expect(engine.calls == ["listener:set", "start", "listener:null", "wipe"])

    try await controller.start()
    #expect(exists(directories.state))
    #expect(exists(directories.cache))
  }

  @Test("a wipe whose caller is cancelled still finishes")
  func cancelledWipe() async throws {
    let controller = controller()
    try await controller.start()
    try writeStateFiles()
    let gate = Gate()
    engine.set(wipeGate: gate)
    let wiping = Task { await controller.wipe() }
    #expect(await waitUntil { engine.calls.contains("wipe") })

    wiping.cancel()
    gate.open()
    await wiping.value

    #expect(controller.status == .off)
    #expect(!exists(directories.root))
  }

  @Test("a wipe whose caller is cancelled while it waits for the start still runs after it")
  func cancelledWipeWaiting() async throws {
    let controller = controller()
    let gate = Gate()
    engine.set(startGate: gate)
    let starting = Task { try await controller.start() }
    #expect(await waitUntil { engine.calls.contains("start") })
    let wiping = Task { await controller.wipe() }

    wiping.cancel()
    gate.open()
    try await starting.value
    await wiping.value

    #expect(engine.calls == ["listener:set", "start", "listener:null", "wipe"])
    #expect(controller.status == .off)
  }

  @Test("a stop whose caller is cancelled while it waits for the start still runs after it")
  func cancelledStopWaiting() async throws {
    let controller = controller()
    let gate = Gate()
    engine.set(startGate: gate)
    let starting = Task { try await controller.start() }
    #expect(await waitUntil { engine.calls.contains("start") })
    let stopping = Task { await controller.stop() }

    stopping.cancel()
    gate.open()
    try await starting.value
    await stopping.value

    #expect(engine.calls == ["listener:set", "start", "listener:null", "stop"])
  }

  @Test("a wipe that arrives while the client is starting waits for the start and then wipes it")
  func wipeWaitsForStart() async throws {
    let controller = controller()
    let gate = Gate()
    engine.set(startGate: gate)
    let starting = Task { try await controller.start() }
    #expect(await waitUntil { engine.calls.contains("start") })
    let wiping = Task { await controller.wipe() }
    // The wipe is queued behind the start, not run inside it
    #expect(!engine.calls.contains("wipe"))

    gate.open()
    try await starting.value
    await wiping.value

    #expect(engine.calls == ["listener:set", "start", "listener:null", "wipe"])
    #expect(controller.status == .off)
  }

  // MARK: Dormant

  @Test("dormant reaches a running client")
  func dormantRunning() async throws {
    let controller = controller()
    try await controller.start()

    await controller.setDormant(true)
    await controller.setDormant(false)

    #expect(engine.calls.filter { $0.hasPrefix("dormant") } == ["dormant:true", "dormant:false"])
  }

  @Test("dormant with nothing running calls nothing, and is applied by the next start")
  func dormantNextStart() async throws {
    let controller = controller()
    await controller.setDormant(true)
    #expect(engine.calls.isEmpty)

    try await controller.start()

    #expect(engine.calls == ["listener:set", "start", "dormant:true"])
  }

  @Test("waking with nothing running keeps the next start awake")
  func wakingKeepsNextStartAwake() async throws {
    let controller = controller()
    await controller.setDormant(true)
    await controller.setDormant(false)

    try await controller.start()

    #expect(engine.calls == ["listener:set", "start"])
  }

  @Test("a client started while dormant is woken by the resume that finds it running")
  func startedDormantThenWoken() async throws {
    let controller = controller()
    await controller.setDormant(true)
    try await controller.start()

    await controller.setDormant(false)

    #expect(engine.calls == ["listener:set", "start", "dormant:true", "dormant:false"])
  }

  @Test(
    "a dormant flag set while the client starts is applied once it runs, and a wake is not undone")
  func dormantWhileStarting() async throws {
    let controller = controller()
    let gate = Gate()
    engine.set(startGate: gate)
    let starting = Task { try await controller.start() }
    #expect(await waitUntil { engine.calls.contains("start") })

    await controller.setDormant(true)
    #expect(!engine.calls.contains("dormant:true"), "applied to a client that is not there yet")
    gate.open()
    try await starting.value
    #expect(engine.calls.last == "dormant:true")

    await controller.setDormant(false)
    #expect(engine.calls.last == "dormant:false")
  }

  @Test("a wake that arrives while the client starts leaves it awake")
  func wakeWhileStarting() async throws {
    let controller = controller()
    await controller.setDormant(true)
    let gate = Gate()
    engine.set(startGate: gate)
    let starting = Task { try await controller.start() }
    #expect(await waitUntil { engine.calls.contains("start") })

    await controller.setDormant(false)
    gate.open()
    try await starting.value

    #expect(!engine.calls.contains("dormant:true"))
  }

  // MARK: Ports

  @Test("a port needs a running session")
  func portNeedsSession() async {
    let controller = controller()

    await #expect(throws: TorNotRunningError.self) {
      try await controller.openPort(isolationKey: "k")
    }
  }

  @Test("a port is the engine's, stays current while the session runs, and ends with it")
  func portLifetime() async throws {
    let controller = controller()
    try await controller.start()

    let port = try await controller.openPort(isolationKey: "whistle-1")

    #expect(port.number == 41000)
    #expect(controller.isCurrent(port))
    await controller.stop()
    #expect(!controller.isCurrent(port))
    try await controller.start()
    #expect(!controller.isCurrent(port), "a port of the first session is current in the second")
  }

  @Test("a port that was opening when the session ended is refused")
  func portOpeningWhileStopped() async throws {
    let controller = controller()
    try await controller.start()
    let gate = Gate()
    engine.set(openPortGate: gate)
    let opening = Task { try await controller.openPort(isolationKey: "whistle-1") }
    #expect(await waitUntil { engine.calls.contains("openPort") })

    await controller.stop()
    gate.open()

    await #expect(throws: TorNotRunningError.self) { try await opening.value }
  }

  @Test(
    "a whistle DID, longer than the native limit, opens a port under a short derived key, and the DID never reaches the engine"
  )
  func longKey() async throws {
    let controller = controller()
    try await controller.start()
    let did = "did:peer:2.Ez6LS" + String(repeating: "x", count: 400)

    let port = try await controller.openPort(isolationKey: did)

    #expect(port.number == 41000)
    let nativeKey = try #require(engine.openedPorts.keys.first)
    #expect(engine.openedPorts.count == 1)
    #expect(nativeKey.count == 64)
    #expect(nativeKey.allSatisfy { "0123456789abcdef".contains($0) })
    #expect(!nativeKey.contains("did:peer"))
    #expect(
      try await controller.openPort(isolationKey: did).number == 41000,
      "the same key is the same port")
    #expect(
      try await controller.openPort(isolationKey: did + "-2").number == 41001,
      "another key is another port")
  }

  @Test("the derived key is the hex SHA-256 of the caller's key")
  func derivedKey() {
    #expect(
      nativeIsolationKey("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(
      nativeIsolationKey("abc")
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  @Test("a blank key is refused before it reaches the engine")
  func blankKey() async throws {
    let controller = controller()
    try await controller.start()

    for key in ["", " ", "\t\n", "\u{A0}"] {
      await #expect(throws: TorIsolationKeyError.self) {
        try await controller.openPort(isolationKey: key)
      }
    }

    #expect(!engine.calls.contains("openPort"))
  }

  @Test("the 65th key is refused by the engine as too_many_ports, and closing one makes room")
  func sixtyFifthKey() async throws {
    let controller = controller()
    try await controller.start()
    for index in 0..<FakeTorEngine.maxPorts {
      _ = try await controller.openPort(isolationKey: "whistle-\(index)")
    }

    let refused = await #expect(throws: TorEngineError.self) {
      try await controller.openPort(isolationKey: "whistle-extra")
    }
    controller.closePort(isolationKey: "whistle-0")
    _ = try await controller.openPort(isolationKey: "whistle-extra")

    #expect(refused?.code == "too_many_ports")
    #expect(engine.openedPorts.count == FakeTorEngine.maxPorts)
  }

  @Test("closing a port by the caller's key closes the derived one")
  func closeByCallerKey() async throws {
    let controller = controller()
    try await controller.start()
    let did = "did:peer:" + String(repeating: "y", count: 300)
    _ = try await controller.openPort(isolationKey: did)

    controller.closePort(isolationKey: did)

    #expect(engine.openedPorts.isEmpty)
  }

  @Test("closing a port reaches the engine only while a session runs")
  func closeNeedsSession() async throws {
    let controller = controller()
    controller.closePort(isolationKey: "x")
    #expect(engine.calls.isEmpty)
    try await controller.start()

    controller.closePort(isolationKey: "x")

    #expect(engine.calls.contains("closePort"))
  }

  // MARK: What the logs and the config print

  @Test("the print of the config and the plan names counts, never a host or a line")
  func printsCounts() throws {
    let config = TorStartConfig(
      stateDir: "/s", cacheDir: "/c", onionHosts: [OnionFixtures.live],
      bridgeLines: [OnionFixtures.webtunnelLine],
      endpoints: [BridgeEndpoint(transport: "webtunnel", port: 1)])
    let setting = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)

    for text in [
      "\(config)", String(reflecting: config), "\(OnionFixtures.hosts)", "\(setting)",
      String(reflecting: setting), "\(TorBridgeSetting.webtunnel(setting))",
      "\(TorBridgePlan.of(.webtunnel(setting)) { [] })",
    ] {
      #expect(!text.contains(OnionFixtures.live), "\(text)")
      #expect(!text.contains("192.0.2.5"), "\(text)")
    }
  }

  // MARK: Where the files are and who may read them

  @Test(
    "a start makes the directories with the protection class and keeps the root out of the backup")
  func startProtectsDirectories() async throws {
    let controller = controller()

    try await controller.start()

    let requested = Dictionary(
      files.requests.map { ($0.path, $0.protection) }, uniquingKeysWith: { $1 })
    for directory in [directories.root, directories.state, directories.cache] {
      #expect(
        requested[directory.path(percentEncoded: false)] == .completeUntilFirstUserAuthentication,
        "\(directory.lastPathComponent)")
    }
    #expect(TorDirectories.fileProtection == .completeUntilFirstUserAuthentication)
    let values = try directories.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  @Test("the files the client makes are given the class once it runs, and again once it stops")
  func filesAreProtected() async throws {
    let controller = controller()
    let guards = directories.state.appending(path: "guards.json")
    let consensus = directories.cache.appending(path: "dir/consensus")
    engine.set(filesOnStart: [guards])
    try FileManager.default.createDirectory(
      at: consensus.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("c".utf8).write(to: consensus)

    try await controller.start()

    func protectionRequests(for url: URL) -> [FileProtectionType?] {
      files.requests.filter { $0.path == url.path(percentEncoded: false) }.map(\.protection)
    }
    #expect(protectionRequests(for: guards) == [.completeUntilFirstUserAuthentication])
    #expect(protectionRequests(for: consensus).last == .completeUntilFirstUserAuthentication)
    let afterStart = files.requests.count

    await controller.stop()

    let after = files.requests.dropFirst(afterStart)
    #expect(after.contains { $0.path == guards.path(percentEncoded: false) })
    #expect(after.allSatisfy { $0.protection == .completeUntilFirstUserAuthentication })
  }

  @Test("a wipe leaves nothing to protect: no directory, and none made by the wipe")
  func wipeMakesNothing() async throws {
    let controller = controller()
    try await controller.start()
    try writeStateFiles()
    let before = files.requests.count

    await controller.wipe()

    #expect(files.requests.count == before)
    #expect(!exists(directories.root))
  }

  // MARK: Holds

  @Test("a release stops the client only when it was the last hold")
  func lastReleaseStops() async throws {
    let controller = controller()
    await controller.hold(.whistles)
    await controller.hold(.settings(screen))
    try await controller.start()
    engine.clearCalls()

    await controller.release(.settings(screen))
    #expect(!engine.calls.contains("stop"))

    await controller.release(.whistles)
    #expect(engine.calls.contains("stop"))
    #expect(controller.status == .off)
  }

  @Test("a hold that was not held changes nothing, and neither does a second release")
  func releaseOfUnheldIsNoOp() async throws {
    let controller = controller()
    await controller.hold(.whistles)
    try await controller.start()
    engine.clearCalls()

    await controller.release(.directory)
    await controller.release(.settings(screen))
    #expect(!engine.calls.contains("stop"))

    await controller.release(.whistles)
    await controller.release(.whistles)
    #expect(engine.calls.filter { $0 == "stop" }.count == 1)
  }

  @Test("a release of the last hold with no client running makes no native call")
  func releaseWithNoClient() async {
    let controller = controller()
    await controller.hold(.settings(screen))

    await controller.release(.settings(screen))

    #expect(engine.calls.isEmpty)
    #expect(controller.status == .off)
  }

  @Test("stop drops every hold, so a release of an old hold stops a later client no more")
  func stopDropsHolds() async throws {
    let controller = controller()
    await controller.hold(.whistles)
    try await controller.start()
    await controller.stop()
    try await controller.start()
    engine.clearCalls()

    await controller.release(.whistles)

    #expect(!engine.calls.contains("stop"))
    #expect(controller.status != .off)
  }

  @Test("a wipe that lands before a start does not leave a client running with no holder")
  func wipeBeforeStartKeepsTheStartsHold() async throws {
    let controller = controller()
    await controller.hold(.settings(screen))
    await controller.wipe()

    try await controller.start(hold: .settings(screen))
    engine.clearCalls()
    await controller.release(.settings(screen))

    #expect(engine.calls.contains("stop"))
    #expect(controller.status == .off)
  }

  @Test("wipe drops every hold")
  func wipeDropsHolds() async throws {
    let controller = controller()
    await controller.hold(.directory)
    try await controller.start()
    await controller.wipe()
    try await controller.start()
    engine.clearCalls()

    await controller.release(.directory)

    #expect(!engine.calls.contains("stop"))
  }

  @Test("a restart for other bridges keeps the holds")
  func restartKeepsHolds() async throws {
    let controller = controller()
    let lines = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)
    try await startOnBridge(controller)
    await controller.hold(.whistles)
    try await controller.reroute(TorBridgeChoice(webtunnel: lines))
    #expect(engine.started.count == 2)
    engine.clearCalls()

    await controller.release(.wake)
    #expect(!engine.calls.contains("stop"), "the restart dropped the other hold")
    await controller.release(.whistles)

    #expect(engine.calls.contains("stop"))
  }

  // MARK: The SOCKS login

  @Test("the login is the key the port was opened with and the secret of the running session")
  func loginIsKeyAndSecret() async throws {
    let controller = controller()
    try await controller.start()
    let port = try await controller.openPort(isolationKey: "did:peer:whistle")

    let login = try controller.socksLogin(port)

    #expect(login.username == nativeIsolationKey("did:peer:whistle"))
    #expect(login.password == engine.secret)
    #expect(login.password.count == 64)
  }

  @Test("the secret is read at each login and kept nowhere: another start gives another one")
  func secretReadFreshAndRotates() async throws {
    let controller = controller()
    try await controller.start()
    let port = try await controller.openPort(isolationKey: "k")
    engine.clearCalls()

    let first = try controller.socksLogin(port)
    let again = try controller.socksLogin(port)
    #expect(engine.calls == ["proxySecret", "proxySecret"])
    #expect(first.password == again.password)

    await controller.stop()
    try await controller.start()
    let renewed = try await controller.openPort(isolationKey: "k")
    #expect(try controller.socksLogin(renewed).password != first.password)
  }

  @Test("a port of an ended session gets no login, and the engine is not asked")
  func endedSessionNoLogin() async throws {
    let controller = controller()
    try await controller.start()
    let port = try await controller.openPort(isolationKey: "k")
    await controller.stop()
    engine.clearCalls()

    #expect(throws: TorNotRunningError.self) { try controller.socksLogin(port) }
    #expect(engine.calls.isEmpty)
    #expect(engine.secret == nil)
  }

  @Test("no secret, username or key reaches the log")
  func secretNeverLogged() async throws {
    let sink = RecordingLogSink()
    let controller = TorController(
      engine: engine, transports: transports, directories: directories,
      onionHosts: OnionFixtures.hosts, portProbe: probe, fileManager: files,
      log: sink.log(.tor))
    try await controller.start()
    let port = try await controller.openPort(isolationKey: "did:peer:whistle-key")
    let login = try controller.socksLogin(port)
    await controller.stop()
    #expect(throws: TorNotRunningError.self) { try controller.socksLogin(port) }

    let log = sink.entries.map(\.message).joined(separator: "\n")
    #expect(!log.contains(login.password))
    #expect(!log.contains(login.username))
    #expect(!log.contains("whistle-key"))
  }
}
