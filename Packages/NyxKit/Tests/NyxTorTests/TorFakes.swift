import Foundation
import NyxDomain
import NyxFixtures
import NyxOnion
import os

@testable import NyxTor

/// A gate a fake waits at until a test opens it: a start that has begun but not ended, a wipe that
/// is running. Opening it is final.
final class Gate: Sendable {
  private struct State {
    var isOpen = false
    var waiters: [CheckedContinuation<Void, Never>] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func wait() async {
    await withCheckedContinuation { continuation in
      let resumeNow = state.withLock { state in
        if state.isOpen { return true }
        state.waiters.append(continuation)
        return false
      }
      if resumeNow { continuation.resume() }
    }
  }

  func open() {
    let waiters = state.withLock { state in
      state.isOpen = true
      defer { state.waiters = [] }
      return state.waiters
    }
    for waiter in waiters { waiter.resume() }
  }
}

/// A `TorEngine` that records what the controller asks and lets a test play the native side. The
/// state is behind a lock: the controller calls it from its own task, the test from another.
final class FakeTorEngine: TorEngine, @unchecked Sendable {
  static let maxKeyBytes = 256
  static let maxPorts = 64

  private struct State {
    var calls: [String] = []
    var started: [TorStartConfig] = []
    var openedPorts: [String: UInt16] = [:]
    var listener: (@Sendable (TorStatus) -> Void)?
    var startFailure: TorEngineError?
    var wipeFailure: TorEngineError?
    var startGate: Gate?
    var wipeGate: Gate?
    var openPortGate: Gate?
    var builtinLines = [
      "Bridge snowflake 192.0.2.3:80 FP fingerprint=FP url=https://broker.invalid/"
    ]
    var nextPort: UInt16 = 41000
    /// The session's SOCKS secret: made by a start, gone with a stop or a wipe, as navia-tor's.
    var secret: String?
    var secretsMade = 0
    /// A file the client "makes" in its state directory when it starts, as Arti does.
    var filesOnStart: [URL] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var calls: [String] { state.withLock { $0.calls } }
  var started: [TorStartConfig] { state.withLock { $0.started } }
  var openedPorts: [String: UInt16] { state.withLock { $0.openedPorts } }
  var listener: (@Sendable (TorStatus) -> Void)? { state.withLock { $0.listener } }
  var builtinLines: [String] { state.withLock { $0.builtinLines } }
  var secret: String? { state.withLock { $0.secret } }

  func set(startFailure: TorEngineError?) { state.withLock { $0.startFailure = startFailure } }
  func set(wipeFailure: TorEngineError?) { state.withLock { $0.wipeFailure = wipeFailure } }
  func set(startGate: Gate?) { state.withLock { $0.startGate = startGate } }
  func set(wipeGate: Gate?) { state.withLock { $0.wipeGate = wipeGate } }
  func set(openPortGate: Gate?) { state.withLock { $0.openPortGate = openPortGate } }
  func set(filesOnStart: [URL]) { state.withLock { $0.filesOnStart = filesOnStart } }
  func clearCalls() { state.withLock { $0.calls = [] } }

  private func record(_ call: String) { state.withLock { $0.calls.append(call) } }

  func start(_ config: TorStartConfig) async throws {
    record("start")
    let gate = state.withLock { $0.startGate }
    await gate?.wait()
    if let failure = state.withLock({ $0.startFailure }) { throw failure }
    let files = state.withLock { state in
      state.started.append(config)
      state.secretsMade += 1
      state.secret = String(format: "%064x", state.secretsMade)
      return state.filesOnStart
    }
    for file in files {
      FileManager.default.createFile(
        atPath: file.path(percentEncoded: false), contents: Data("x".utf8))
    }
  }

  func setStatusListener(_ listener: (@Sendable (TorStatus) -> Void)?) throws {
    state.withLock { state in
      state.calls.append(listener == nil ? "listener:null" : "listener:set")
      state.listener = listener
    }
    // The native client reports its current status to a new listener at once
    listener?(.off)
  }

  func openPort(isolationKey: String) async throws -> UInt16 {
    record("openPort")
    let gate = state.withLock { $0.openPortGate }
    await gate?.wait()
    // navia-tor's rules: a key of 1 to 256 bytes, 64 ports per session
    if isolationKey.isEmpty || isolationKey.utf8.count > Self.maxKeyBytes {
      throw TorEngineError(code: "invalid_isolation_key")
    }
    return try state.withLock { state in
      if let port = state.openedPorts[isolationKey] { return port }
      if state.openedPorts.count >= Self.maxPorts { throw TorEngineError(code: "too_many_ports") }
      let port = state.nextPort
      state.nextPort += 1
      state.openedPorts[isolationKey] = port
      return port
    }
  }

  func closePort(isolationKey: String) throws {
    state.withLock { state in
      state.calls.append("closePort")
      state.openedPorts.removeValue(forKey: isolationKey)
    }
  }

  func proxySecret() throws -> String {
    try state.withLock { state in
      state.calls.append("proxySecret")
      guard let secret = state.secret else { throw TorEngineError(code: "not_started") }
      return secret
    }
  }

  func setDormant(_ dormant: Bool) throws {
    record("dormant:\(dormant)")
  }

  func stop() async throws {
    state.withLock { state in
      state.calls.append("stop")
      state.openedPorts.removeAll()
      state.secret = nil
    }
  }

  func wipe() async throws {
    record("wipe")
    let gate = state.withLock { $0.wipeGate }
    await gate?.wait()
    if let failure = state.withLock({ $0.wipeFailure }) { throw failure }
    state.withLock { state in
      state.openedPorts.removeAll()
      state.secret = nil
    }
  }

  func wipePaths(stateDir: String, cacheDir: String) async throws {
    record("wipePaths")
    if let failure = state.withLock({ $0.wipeFailure }) { throw failure }
  }

  func builtinSnowflakeBridgeLines() throws -> [String] { builtinLines }

  /// The native client reports `status`, from whichever thread it likes.
  func emit(_ status: TorStatus) {
    listener?(status)
  }
}

final class FakeBridgeTransports: BridgeTransports, @unchecked Sendable {
  private struct State {
    var started: [String] = []
    var stopAllCalls = 0
    var failed: Set<String> = []
    var stateReads: [String] = []
    var failure: BridgeTransportError?
    var nextPort: UInt16 = 51000
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var started: [String] { state.withLock { $0.started } }
  var stopAllCalls: Int { state.withLock { $0.stopAllCalls } }
  var stateReads: [String] { state.withLock { $0.stateReads } }

  /// The listener of `transport` dies without a stop, as when the OS closes the socket of a
  /// suspended app.
  func fail(_ transport: String) { state.withLock { _ = $0.failed.insert(transport) } }

  func set(failure: BridgeTransportError?) { state.withLock { $0.failure = failure } }

  func start(_ transport: String) async throws -> UInt16 {
    try state.withLock { state in
      if let failure = state.failure { throw failure }
      state.started.append(transport)
      let port = state.nextPort
      state.nextPort += 1
      return port
    }
  }

  func hasFailed(_ transport: String) async -> Bool {
    state.withLock { state in
      state.stateReads.append(transport)
      return state.failed.contains(transport)
    }
  }

  /// Clears a failure, as go-pt's `Stop` does.
  func stopAll() async {
    state.withLock { state in
      state.stopAllCalls += 1
      state.failed.removeAll()
    }
  }
}

/// A `PortProbe` that answers for every port until a test makes one refuse, and records the ports
/// it was asked about.
final class FakePortProbe: PortProbe, @unchecked Sendable {
  private struct State {
    var refused: Set<UInt16> = []
    var probed: [UInt16] = []
    var onProbe: @Sendable () -> Void = {}
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var probed: [UInt16] { state.withLock { $0.probed } }

  /// Nothing answers on `port` any more.
  func refuse(_ port: UInt16) { state.withLock { _ = $0.refused.insert(port) } }

  /// Runs `action` while a port is being asked.
  func whileProbing(_ action: @escaping @Sendable () -> Void) {
    state.withLock { $0.onProbe = action }
  }

  func accepts(_ port: UInt16) async -> Bool {
    state.withLock { $0.onProbe }()
    return state.withLock { state in
      state.probed.append(port)
      return !state.refused.contains(port)
    }
  }
}

/// `TorPorts` of a test: ports that are current until `end()`, and a record of the keys opened and
/// closed.
final class FakePorts: TorPorts, @unchecked Sendable {
  private struct State {
    var running = true
    var loginFails = false
    var opened: [String] = []
    var closed: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let numbers: @Sendable (String) -> UInt16
  private let generation: UInt64
  private let secret: String

  init(port: UInt16, generation: UInt64 = 1, secret: String = FakeSocksServer.defaultSecret) {
    numbers = { _ in port }
    self.generation = generation
    self.secret = secret
  }

  /// Ports that differ by key: the port of `isolationKey` in `ports`.
  init(
    ports: [String: UInt16], generation: UInt64 = 1, secret: String = FakeSocksServer.defaultSecret
  ) {
    numbers = { ports[$0] ?? 1 }
    self.generation = generation
    self.secret = secret
  }

  var opened: [String] { state.withLock { $0.opened } }
  var closed: [String] { state.withLock { $0.closed } }

  /// The Tor session ends: every port of it stops being current, and no new one opens.
  func end() { state.withLock { $0.running = false } }

  func openPort(isolationKey: String) async throws -> TorPort {
    try state.withLock { state in
      guard state.running else { throw TorNotRunningError() }
      state.opened.append(isolationKey)
    }
    return TorPort(
      number: numbers(isolationKey), generation: generation,
      username: nativeIsolationKey(isolationKey))
  }

  /// The native client has no secret to give (`not_started`).
  func failLogin() { state.withLock { $0.loginFails = true } }

  func socksLogin(_ port: TorPort) throws -> TorSocksLogin {
    guard state.withLock({ $0.running }) else { throw TorNotRunningError() }
    if state.withLock({ $0.loginFails }) { throw TorEngineError(code: "not_started") }
    return TorSocksLogin(username: port.username, password: secret)
  }

  func closePort(isolationKey: String) {
    state.withLock { $0.closed.append(isolationKey) }
  }

  func isCurrent(_ port: TorPort) -> Bool {
    state.withLock { $0.running }
  }
}

/// Preferences that refuse a read or a write when a test says so, over the in-memory ones.
final class FailingPreferences: AutoDownloadPreferences, @unchecked Sendable {
  struct Failure: Error {}

  private struct State {
    var failReads = false
    var failWrites = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let base: any AutoDownloadPreferences

  init(wrapping base: any AutoDownloadPreferences) {
    self.base = base
  }

  var failReads: Bool {
    get { state.withLock { $0.failReads } }
    set { state.withLock { $0.failReads = newValue } }
  }

  var failWrites: Bool {
    get { state.withLock { $0.failWrites } }
    set { state.withLock { $0.failWrites = newValue } }
  }

  func getString(_ key: String) throws -> String? {
    if failReads { throw Failure() }
    return try base.getString(key)
  }

  func putString(_ key: String, _ value: String) throws {
    if failWrites { throw Failure() }
    try base.putString(key, value)
  }

  func putStrings(_ values: [String: String]) throws {
    if failWrites { throw Failure() }
    try base.putStrings(values)
  }
}

/// The route memory of a controller, in memory.
final class FakeBridgeMemory: TorBridgeMemoryStore, @unchecked Sendable {
  private let stored = OSAllocatedUnfairLock<TorBridgeMemory?>(initialState: nil)

  var memory: TorBridgeMemory? {
    get { stored.withLock { $0 } }
    set { stored.withLock { $0 = newValue } }
  }

  func read() -> TorBridgeMemory? { memory }

  func write(_ memory: TorBridgeMemory?) { self.memory = memory }
}

/// The default network, which a test turns off and on and says has changed.
final class FakeTorNetwork: TorNetwork, @unchecked Sendable {
  private struct State {
    var online = true
    var changes: UInt64 = 0
    var subscribers: [AsyncStream<TorNetworkEvent>.Continuation] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var isOnline: Bool { state.withLock { $0.online } }

  var changes: UInt64 { state.withLock { $0.changes } }

  func events() -> AsyncStream<TorNetworkEvent> {
    let (stream, continuation) = AsyncStream.makeStream(of: TorNetworkEvent.self)
    state.withLock { $0.subscribers.append(continuation) }
    return stream
  }

  /// As `PathTorNetwork`: a network that comes back is also a changed one, once it has settled.
  func set(online: Bool) {
    state.withLock { state in
      let cameBack = online && !state.online
      state.online = online
      if cameBack { state.changes += 1 }
      for subscriber in state.subscribers {
        subscriber.yield(.online(online))
        if cameBack { subscriber.yield(.changed) }
      }
    }
  }

  /// The default network is another one, and has settled.
  func change() {
    state.withLock { state in
      state.changes += 1
      for subscriber in state.subscribers { subscriber.yield(.changed) }
    }
  }
}

/// The clock of a controller, which a test moves.
final class FakeNow: Sendable {
  private let millis = OSAllocatedUnfairLock(initialState: Int64(1_700_000_000_000))

  var now: Int64 { millis.withLock { $0 } }

  func advance(minutes: Int64) { millis.withLock { $0 += minutes * 60_000 } }
}
