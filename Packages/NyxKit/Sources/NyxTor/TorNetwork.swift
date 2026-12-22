import Foundation
import Network
import os

/// What the Tor client's supervisor reads of the phone's network: whether a default network exists,
/// and when the default network changed. It makes no request of its own on any network.
public enum TorNetworkEvent: Sendable, Equatable {
  /// Whether the phone has a default network, on a change of that.
  case online(Bool)

  /// The default network is another one now, and has settled.
  case changed
}

public protocol TorNetwork: Sendable {
  /// Whether the phone has a default network now. True while that is not known yet.
  var isOnline: Bool { get }

  /// How many settled changes there have been, whoever listened. A client that began to start
  /// when this read `n` and finds another value later missed a change.
  var changes: UInt64 { get }

  /// The events from now on. Nothing is observed before the first call.
  func events() -> AsyncStream<TorNetworkEvent>
}

/// A network that is always up and never changes, for a build or test without a monitor.
struct StaticTorNetwork: TorNetwork {
  var isOnline: Bool { true }

  var changes: UInt64 { 0 }

  func events() -> AsyncStream<TorNetworkEvent> { AsyncStream { _ in } }
}

/// `TorNetwork` over `NWPathMonitor`: online is `path.status == .satisfied`; a change is
/// `unsatisfied -> satisfied`, or another first interface type, after it has settled for
/// `settle`. Interface types are compared in memory and never stored. The monitor starts with the
/// first read, not when the object is made.
public final class PathTorNetwork: TorNetwork, @unchecked Sendable {
  private struct State {
    var monitor: NWPathMonitor?
    var online = true
    var interface: NWInterface.InterfaceType?
    var seenFirst = false
    var settle: Task<Void, Never>?
    var subscribers: [UInt64: AsyncStream<TorNetworkEvent>.Continuation] = [:]
    var next: UInt64 = 0
    var changes: UInt64 = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let settle: Duration
  private let queue = DispatchQueue(label: "chat.nyx.tor.network")

  public init(settle: Duration = .seconds(2)) {
    self.settle = settle
  }

  public var isOnline: Bool {
    start()
    return state.withLock { $0.online }
  }

  public var changes: UInt64 { state.withLock { $0.changes } }

  public func events() -> AsyncStream<TorNetworkEvent> {
    start()
    let (stream, continuation) = AsyncStream.makeStream(of: TorNetworkEvent.self)
    let id = state.withLock { state -> UInt64 in
      state.next += 1
      state.subscribers[state.next] = continuation
      // The first report may have come before anyone listened
      continuation.yield(.online(state.online))
      return state.next
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
    }
    return stream
  }

  private func start() {
    let monitor = state.withLock { state -> NWPathMonitor? in
      guard state.monitor == nil else { return nil }
      let monitor = NWPathMonitor()
      state.monitor = monitor
      return monitor
    }
    guard let monitor else { return }
    monitor.pathUpdateHandler = { [weak self] path in self?.update(path) }
    monitor.start(queue: queue)
  }

  private func update(_ path: NWPath) {
    let online = path.status == .satisfied
    let interface = [NWInterface.InterfaceType.wifi, .cellular, .wiredEthernet, .other]
      .first { path.usesInterfaceType($0) }
    state.withLock { state in
      // The first report after registration is not a change
      let first = !state.seenFirst
      state.seenFirst = true
      let cameBack = online && !state.online
      let moved = online && state.interface != nil && interface != state.interface
      if online != state.online {
        for continuation in state.subscribers.values { continuation.yield(.online(online)) }
      }
      state.online = online
      if online { state.interface = interface }
      guard !first, cameBack || moved else { return }
      state.settle?.cancel()
      state.settle = Task { [weak self, settle] in
        guard (try? await Task.sleep(for: settle)) != nil else { return }
        self?.state.withLock { state in
          state.changes += 1
          for continuation in state.subscribers.values { continuation.yield(.changed) }
        }
      }
    }
  }
}
