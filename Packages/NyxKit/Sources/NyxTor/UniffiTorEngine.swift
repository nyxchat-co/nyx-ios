import Foundation
@preconcurrency import NaviaTor
import os

/// `TorEngine` on navia-tor (`navia_torFFI`, Arti), the second native library of the Navia build.
/// UniFFI types stay in this file.
///
/// Building this object makes no native call: the manager is made by the first call that needs
/// it, so an app that never opens a whistle never starts Arti. The framework is dynamic, though,
/// so dyld maps it when the app launches, where Android loads `libnavia_tor.so` at the first call
/// (`docs/parity.md`, Tor).
///
/// Every failure of the library leaves as a `TorEngineError` with its fixed code. The text of a
/// native error is never copied: Arti's own messages can name onion hosts, bridge addresses or
/// relays.
///
/// `@unchecked Sendable`: `TorManager` is `Send + Sync`, "all methods may be called from any
/// thread" (navia-tor's `TorManager` documentation), and the one mutable field, the manager made on
/// demand, is behind a lock.
final class UniffiTorEngine: TorEngine, @unchecked Sendable {
  static let codeInternal = "internal"

  private struct State {
    var manager: TorManager?
    // The native side keeps a callback pointer, so the Swift object has to stay reachable.
    var listener: StatusForwarder?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func start(_ config: TorStartConfig) async throws {
    let manager = manager()
    let native = TorConfig(
      stateDir: config.stateDir, cacheDir: config.cacheDir, onionHosts: config.onionHosts,
      bridgeLines: config.bridgeLines,
      ptEndpoints: config.endpoints.map { PtEndpoint(transport: $0.transport, port: $0.port) })
    try await guarded { try await manager.start(config: native) }
  }

  func setStatusListener(_ listener: (@Sendable (TorStatus) -> Void)?) throws {
    let forwarder = listener.map(StatusForwarder.init)
    let manager: TorManager? = state.withLock { state in
      // Nothing to remove when no listener is set, and no manager to ask.
      if forwarder == nil && state.listener == nil { return nil }
      state.listener = forwarder
      if state.manager == nil { state.manager = TorManager() }
      return state.manager
    }
    manager?.setStatusListener(listener: forwarder)
  }

  func openPort(isolationKey: String) async throws -> UInt16 {
    let manager = manager()
    return try await guarded { try await manager.openPort(isolationKey: isolationKey) }
  }

  func closePort(isolationKey: String) throws {
    manager().closePort(isolationKey: isolationKey)
  }

  func proxySecret() throws -> String {
    do {
      return try manager().proxySecret()
    } catch let error as TorError {
      throw TorEngineError(code: Self.code(of: error))
    } catch {
      throw TorEngineError(code: Self.codeInternal)
    }
  }

  func setDormant(_ dormant: Bool) throws {
    manager().setDormant(dormant: dormant)
  }

  func stop() async throws {
    let manager = manager()
    try await guarded { try await manager.stop() }
  }

  func wipe() async throws {
    let manager = manager()
    try await guarded { try await manager.wipe() }
  }

  func wipePaths(stateDir: String, cacheDir: String) async throws {
    let manager = manager()
    try await guarded { try await manager.wipePaths(stateDir: stateDir, cacheDir: cacheDir) }
  }

  func builtinSnowflakeBridgeLines() throws -> [String] {
    NaviaTor.builtinSnowflakeBridgeLines()
  }

  private func manager() -> TorManager {
    state.withLock { state in
      if let manager = state.manager { return manager }
      let manager = TorManager()
      state.manager = manager
      return manager
    }
  }

  /// `body`, with the library's errors as `TorEngineError`. A cancellation passes through; UniFFI's
  /// async calls ignore it, so a cancelled caller still waits for the call to finish.
  private func guarded<T>(_ body: () async throws -> T) async throws -> T {
    do {
      return try await body()
    } catch let error as CancellationError {
      throw error
    } catch let error as TorError {
      throw TorEngineError(code: Self.code(of: error))
    } catch {
      throw TorEngineError(code: Self.codeInternal)
    }
  }

  /// The stable code of a navia-tor error: its case in snake case (`ClientInit` is `client_init`),
  /// which no case carries as data. The case carries the library's message, which is dropped.
  static func code(of error: TorError) -> String {
    switch error {
    case .InvalidConfig: "invalid_config"
    case .InvalidOnionHost: "invalid_onion_host"
    case .InvalidBridgeLine: "invalid_bridge_line"
    case .UnsupportedTransport: "unsupported_transport"
    case .InvalidPtEndpoint: "invalid_pt_endpoint"
    case .MissingPtEndpoint: "missing_pt_endpoint"
    case .AlreadyStarted: "already_started"
    case .NotStarted: "not_started"
    case .ClientInit: "client_init"
    case .ListenerFailed: "listener_failed"
    case .TooManyPorts: "too_many_ports"
    case .InvalidIsolationKey: "invalid_isolation_key"
    case .StateIo: "state_io"
    case .NotConfigured: "not_configured"
    case .InvalidPowArgument: "invalid_pow_argument"
    case .PowCancelled: "pow_cancelled"
    case .Internal: codeInternal
    }
  }

  /// The status of the native client in the app's words. A stall carries the library's stable code,
  /// never Arti's text.
  static func status(of native: NaviaTor.TorStatus) -> TorStatus {
    switch native {
    case .off: .off
    case .bootstrapping(let pct): .bootstrapping(percent: min(max(Int(pct), 0), 100))
    case .ready: .ready
    case .stalled(let reason): .failed(code: reason)
    }
  }
}

/// Forwards navia-tor's status to a closure.
private final class StatusForwarder: StatusListener, @unchecked Sendable {
  private let forward: @Sendable (TorStatus) -> Void

  init(_ forward: @escaping @Sendable (TorStatus) -> Void) {
    self.forward = forward
  }

  func onStatus(status: NaviaTor.TorStatus) {
    forward(UniffiTorEngine.status(of: status))
  }
}
