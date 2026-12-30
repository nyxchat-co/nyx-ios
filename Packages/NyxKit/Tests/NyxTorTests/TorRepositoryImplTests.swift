import Foundation
import NyxDomain
import NyxFixtures
import NyxTestSupport
import Testing
import os

@testable import NyxTor

/// `TorRepositoryImpl`: Tor's status as the settings screen reads it, and the bridge choice between
/// the screen and the controller, over the real controller on a scripted engine. The port of
/// nyx-android's `TorRepositoryImplTest`.
@Suite(.timeLimit(.minutes(2)))
final class TorRepositoryImplTests: @unchecked Sendable {
  private let folder = TemporaryFolder()
  private let engine = FakeTorEngine()
  private let transports = FakeBridgeTransports()
  private let preferences = InMemoryAutoDownloadPreferences()
  private let controller: TorController

  init() {
    controller = TorController(
      engine: engine, transports: transports, directories: .under(folder.url),
      onionHosts: OnionFixtures.hosts, portProbe: FakePortProbe())
  }

  private func repository(preferences: (any AutoDownloadPreferences)? = nil) -> TorRepositoryImpl {
    TorRepositoryImpl(
      controller: controller, store: TorBridgeStore(preferences: preferences ?? self.preferences))
  }

  // MARK: Status

  @Test(
    "every status of the controller reads as a state of the screen",
    arguments: [
      (TorStatus.off, TorState.off),
      (.bootstrapping(percent: 0), .connecting(percent: 0)),
      (.bootstrapping(percent: 42), .connecting(percent: 42)),
      (.ready, .connected),
      (.failed(code: "something_new"), .failed(.other)),
    ])
  func statusReadsAsState(status: TorStatus, state: TorState) {
    #expect(TorRepositoryImpl.state(of: status, offline: false) == state)
  }

  @Test(
    "every failure code of the client has a reason a person can act on",
    arguments: [
      ("offline", TorFailure.offline),
      ("filtered", .blocked), ("cant_reach_tor", .blocked), ("cant_bootstrap", .blocked),
      ("blocked", .blocked),
      ("clock_skewed", .clockSkewed),
      ("invalid_bridge_line", .bridge), ("pt_start_failed", .bridge),
      ("unsupported_transport", .bridge), ("listen_failed", .bridge), ("invalid_config", .bridge),
      ("no_onion_hosts", .unavailable), ("library_unavailable", .unavailable),
      ("client_init", .unavailable), ("bootstrap_failed", .blocked),
    ])
  func failureCodeReadsAsReason(code: String, failure: TorFailure) {
    #expect(TorRepositoryImpl.state(of: .failed(code: code), offline: true) == .failed(failure))
  }

  @Test("offline is a blocked network, not an offline phone, while the phone has a network")
  func offlineWithTheNetworkUpIsBlocked() {
    #expect(
      TorRepositoryImpl.state(of: .failed(code: "offline"), offline: false) == .failed(.blocked))
  }

  @Test("another network is told to whoever asks, and the network going away is not")
  func networkChanges() async {
    let network = FakeTorNetwork()
    let controller = TorController(
      engine: engine, transports: transports, directories: .under(folder.url),
      onionHosts: OnionFixtures.hosts, portProbe: FakePortProbe(), network: network)
    let repository = TorRepositoryImpl(
      controller: controller, store: TorBridgeStore(preferences: preferences))
    let seen = OSAllocatedUnfairLock(initialState: 0)
    let stream = repository.networkChanges()
    let reading = Task { for await _ in stream { seen.withLock { $0 += 1 } } }
    defer { reading.cancel() }

    network.set(online: false)
    network.change()

    #expect(await waitUntil { seen.withLock { $0 } == 1 })
  }

  @Test("the stream follows the client from off through bootstrapping to ready and a failure")
  func streamFollowsTheClient() async throws {
    var states = repository().state().makeAsyncIterator()
    #expect(await states.next() == .off)

    try await controller.start()
    #expect(await states.next() == .connecting(percent: 0))
    engine.emit(.bootstrapping(percent: 45))
    #expect(await states.next() == .connecting(percent: 45))
    engine.emit(.ready)
    #expect(await states.next() == .connected)
    engine.emit(.failed(code: "blocked"))
    #expect(await states.next() == .failed(.blocked))
  }

  // MARK: Bridges

  @Test("the saved choice reads back as a config, the lines as the text the person pasted")
  func savedChoiceReadsBack() async throws {
    let repository = repository()
    let line = OnionFixtures.webtunnelLine
    let config = TorBridgeConfig(webtunnelLines: line)

    try await repository.applyBridges(
      TorBridgeConfig(webtunnelLines: "  \(line)  \n\n"))

    #expect(try repository.bridges() == config)
    #expect(
      try TorBridgeStore(preferences: preferences).current()
        == TorBridgeChoice(webtunnel: .parse(line)))
    try await repository.applyBridges(TorBridgeConfig())
    #expect(try repository.bridges() == TorBridgeConfig())
  }

  @Test("saved lines this build cannot read are an unreadable-bridges error, not no bridge")
  func unreadableSavedLinesAreReported() throws {
    preferences.values = ["tor_bridge": #"{"lines":["obfs4 192.0.2.1:443"]}"#]

    #expect(throws: UnreadableTorBridgesError.self) { try repository().bridges() }
  }

  @Test(
    "a line that is not a webtunnel line is refused, restarts nothing, and the old choice stays",
    arguments: [
      "obfs4 192.0.2.1:443 \(String(repeating: "A", count: 40))",
      "not a bridge line at all", "webtunnel 192.0.2.1:443\u{7}", "webtunnel", "Bridge webtunnel",
      "webtunnel 192.0.2.1:443", "webtunnel [2001:db8::1]:443",
    ])
  func refusedLines(text: String) async throws {
    let repository = repository()
    let saved = try TorBridgeChoice(webtunnel: .parse(OnionFixtures.webtunnelLine))
    try await repository.applyBridges(TorBridgeConfig(webtunnelLines: OnionFixtures.webtunnelLine))
    try await controller.start(choice: { saved }, hold: .whistles)
    let starts = engine.started.count

    await #expect(throws: InvalidTorBridgesError.self) {
      try await repository.applyBridges(
        TorBridgeConfig(webtunnelLines: text))
    }

    #expect(try TorBridgeStore(preferences: preferences).current() == saved)
    #expect(engine.started.count == starts)
  }

  @Test("a choice that cannot be saved or read is the preferences' own error, not a refusal")
  func preferencesFailures() async throws {
    let failing = FailingPreferences(wrapping: preferences)
    let repository = repository(preferences: failing)
    failing.failWrites = true

    await #expect(throws: FailingPreferences.Failure.self) {
      try await repository.applyBridges(
        TorBridgeConfig(webtunnelLines: OnionFixtures.webtunnelLine))
    }

    failing.failReads = true
    #expect(throws: FailingPreferences.Failure.self) { try repository.bridges() }
  }

  // MARK: Start, release and reset

  @Test("start gives the client the saved bridges")
  func startGivesTheSavedBridges() async throws {
    let repository = repository()
    try await repository.applyBridges(
      TorBridgeConfig(webtunnelLines: OnionFixtures.webtunnelLine))

    try await repository.start()

    let config = try #require(engine.started.last)
    #expect(config.bridgeLines == [OnionFixtures.webtunnelLine])
    #expect(transports.started == ["webtunnel"], "the bridge is the only route")
  }

  @Test("start wakes the client first, so a flag left by the background does not sleep it")
  func startWakesTheClient() async throws {
    await controller.setDormant(true)

    try await repository().start()

    #expect(engine.calls == ["listener:set", "start"], "no dormant:true after the start")
  }

  @Test("start holds Tor for the screen, and release ends that hold only")
  func releaseEndsTheScreensHoldOnly() async throws {
    let repository = repository()
    await controller.hold(.whistles)
    try await repository.start()

    await repository.release()
    #expect(!engine.calls.contains("stop"), "a whistle still holds Tor")

    await controller.release(.whistles)
    #expect(engine.calls.last == "stop")
  }

  @Test("a screen that was left releases only its own hold, not the one opened after it")
  func lateReleaseKeepsTheNewScreensHold() async throws {
    let left = repository()
    let current = repository()
    try await left.start()
    try await current.start()

    await left.release()
    #expect(!engine.calls.contains("stop"), "the open screen still holds Tor")

    await current.release()
    #expect(engine.calls.last == "stop")
  }

  @Test("with no other hold, release stops the client the screen started")
  func releaseStopsTheScreensClient() async throws {
    let repository = repository()
    try await repository.start()

    await repository.release()

    #expect(engine.calls.last == "stop")
    #expect(!engine.calls.contains("wipe"))
  }

  @Test("start reads the choice before it asks the client for anything")
  func unreadableChoiceStartsNothing() async throws {
    let failing = FailingPreferences(wrapping: preferences)
    failing.failReads = true

    await #expect(throws: FailingPreferences.Failure.self) {
      try await repository(preferences: failing).start()
    }

    #expect(engine.calls.isEmpty)
    #expect(transports.started.isEmpty)
    await controller.release(.settings(UUID()))
    #expect(engine.calls.isEmpty, "no hold was taken, so the release stops nothing")
  }

  @Test("reset wipes the client and leaves the saved bridges")
  func resetLeavesTheBridges() async throws {
    let repository = repository()
    try await repository.applyBridges(TorBridgeConfig(webtunnelLines: OnionFixtures.webtunnelLine))
    try await repository.start()

    await repository.reset()

    #expect(engine.calls.last == "wipe")
    #expect(
      try repository.bridges() == TorBridgeConfig(webtunnelLines: OnionFixtures.webtunnelLine))
  }
}
