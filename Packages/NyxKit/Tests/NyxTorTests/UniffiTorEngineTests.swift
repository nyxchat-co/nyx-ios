import Foundation
@preconcurrency import NaviaTor
import NyxFixtures
import Testing

@testable import NyxTor

/// `UniffiTorEngine` over the real navia-tor library, with no network: the mapping of its errors
/// and statuses, and the calls that finish before any circuit is built. A call that would start
/// Arti is not made.
@Suite(.timeLimit(.minutes(2)))
struct UniffiTorEngineTests {
  private func code(_ body: () async throws -> Void) async -> String? {
    do {
      try await body()
    } catch let error as TorEngineError {
      return error.code
    } catch {
      return "other: \(error)"
    }
    return nil
  }

  private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "UniffiTorEngineTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  // MARK: The mapping

  @Test("each navia-tor error maps to its snake case code, and its text is dropped")
  func errorCodes() {
    let cases: [(TorError, String)] = [
      (.InvalidConfig(message: "m"), "invalid_config"),
      (.InvalidOnionHost(message: "m"), "invalid_onion_host"),
      (.InvalidBridgeLine(message: "m"), "invalid_bridge_line"),
      (.UnsupportedTransport(message: "m"), "unsupported_transport"),
      (.InvalidPtEndpoint(message: "m"), "invalid_pt_endpoint"),
      (.MissingPtEndpoint(message: "m"), "missing_pt_endpoint"),
      (.AlreadyStarted(message: "m"), "already_started"),
      (.NotStarted(message: "m"), "not_started"),
      (.ClientInit(message: "m"), "client_init"),
      (.ListenerFailed(message: "m"), "listener_failed"),
      (.TooManyPorts(message: "m"), "too_many_ports"),
      (.InvalidIsolationKey(message: "m"), "invalid_isolation_key"),
      (.StateIo(message: "m"), "state_io"),
      (.NotConfigured(message: "m"), "not_configured"),
      (.InvalidPowArgument(message: "m"), "invalid_pow_argument"),
      (.PowCancelled(message: "m"), "pow_cancelled"),
      (.Internal(message: "m"), "internal"),
    ]
    for (error, expected) in cases {
      #expect(UniffiTorEngine.code(of: error) == expected)
    }
  }

  @Test(
    "the native status maps to the app's: bootstrapping is clamped to 0...100, a stall is a failure with its code"
  )
  func statusMapping() {
    #expect(UniffiTorEngine.status(of: .off) == .off)
    #expect(UniffiTorEngine.status(of: .bootstrapping(pct: 0)) == .bootstrapping(percent: 0))
    #expect(UniffiTorEngine.status(of: .bootstrapping(pct: 45)) == .bootstrapping(percent: 45))
    #expect(UniffiTorEngine.status(of: .bootstrapping(pct: 255)) == .bootstrapping(percent: 100))
    #expect(UniffiTorEngine.status(of: .ready) == .ready)
    #expect(UniffiTorEngine.status(of: .stalled(reason: "offline")) == .failed(code: "offline"))
  }

  // MARK: The real library

  @Test("the built-in Snowflake lines come through the engine")
  func builtinLines() throws {
    let lines = try UniffiTorEngine().builtinSnowflakeBridgeLines()

    #expect(!lines.isEmpty)
    #expect(lines.allSatisfy { $0.hasPrefix("Bridge snowflake ") })
  }

  @Test("a port before a start is not_started")
  func portBeforeStart() async {
    let engine = UniffiTorEngine()

    let failure = await code { _ = try await engine.openPort(isolationKey: "k") }

    #expect(failure == "not_started")
  }

  @Test("closing a port and dormant before a start are no errors")
  func closeAndDormantBeforeStart() throws {
    let engine = UniffiTorEngine()

    try engine.closePort(isolationKey: "k")
    try engine.setDormant(true)
    try engine.setDormant(false)
  }

  @Test(
    "a start with an address that is not a version 3 onion host is refused with invalid_onion_host, before any network"
  )
  func badOnionHost() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = UniffiTorEngine()
    let config = TorStartConfig(
      stateDir: directory.appending(path: "state").path(percentEncoded: false),
      cacheDir: directory.appending(path: "cache").path(percentEncoded: false),
      onionHosts: ["example.com"], bridgeLines: [], endpoints: [])

    let failure = await code { try await engine.start(config) }

    #expect(failure == "invalid_onion_host")
  }

  @Test("a start with a bridge line of another transport is refused before any network")
  func badBridgeLine() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = UniffiTorEngine()
    let config = TorStartConfig(
      stateDir: directory.appending(path: "state").path(percentEncoded: false),
      cacheDir: directory.appending(path: "cache").path(percentEncoded: false),
      onionHosts: [OnionFixtures.live],
      bridgeLines: ["Bridge obfs4 192.0.2.5:443 \(String(repeating: "1", count: 40))"],
      endpoints: [])

    let failure = await code { try await engine.start(config) }

    #expect(
      ["unsupported_transport", "invalid_bridge_line"].contains(failure ?? ""),
      "\(failure ?? "nil")")
  }

  @Test("wipePaths deletes what is under the two directories, with no client started")
  func wipePaths() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let state = directory.appending(path: "tor/state")
    let cache = directory.appending(path: "tor/cache")
    for (folder, name) in [(state, "keys"), (cache, "consensus")] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("x".utf8).write(to: folder.appending(path: name))
    }

    try await UniffiTorEngine().wipePaths(
      stateDir: state.path(percentEncoded: false), cacheDir: cache.path(percentEncoded: false))

    #expect(
      !FileManager.default.fileExists(
        atPath: state.appending(path: "keys").path(percentEncoded: false)))
    #expect(
      !FileManager.default.fileExists(
        atPath: cache.appending(path: "consensus").path(percentEncoded: false)))
  }

  @Test(
    "the status listener can be set and removed with no client, and a removal with none set calls nothing"
  )
  func listener() throws {
    let engine = UniffiTorEngine()

    try engine.setStatusListener(nil)
    try engine.setStatusListener { _ in }
    try engine.setStatusListener(nil)
  }

  @Test("without a session there is no proxy secret, and the error is the fixed code")
  func noSecretWithoutSession() throws {
    let engine = UniffiTorEngine()

    do {
      _ = try engine.proxySecret()
      Issue.record("a secret was given without a session")
    } catch let error as TorEngineError {
      #expect(error.code == "not_started")
    }
  }
}
