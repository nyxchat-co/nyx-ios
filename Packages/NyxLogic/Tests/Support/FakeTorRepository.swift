import NyxDomain
import os

/// An in-memory `TorRepository`. Each call is recorded in `calls`; `state()` follows `set(_:)`.
///
/// Unstubbed, the saved choice is no bridge and a start, an apply or a reset finishes at once.
public final class FakeTorRepository: TorRepository {
  public enum Call: Hashable, Sendable {
    case applyBridges(TorBridgeConfig)
    case start
    case release
    case reset
  }

  public struct Stubs: Sendable {
    public var bridges: @Sendable () throws -> TorBridgeConfig = { TorBridgeConfig() }
    public var applyBridges: @Sendable (TorBridgeConfig) async throws -> Void = { _ in }
    public var start: @Sendable () async throws -> Void = {}
    public var release: @Sendable () async -> Void = {}
    public var reset: @Sendable () async -> Void = {}

    public init() {}
  }

  private let tor: StateCell<TorState>
  private let routeCell = StateCell(TorRouteState())
  private let changes = OSAllocatedUnfairLock(
    initialState: [AsyncStream<Void>.Continuation]())
  private let recorded = FakeState<Call, Stubs>(Stubs())

  public init(state: TorState = .off) {
    tor = StateCell(state)
  }

  public var calls: [Call] { recorded.calls }

  public func stub(_ update: (inout Stubs) -> Void) { recorded.stub(update) }

  /// Tor moves to `state`.
  public func set(_ state: TorState) { tor.value = state }

  /// The route moves to `route`.
  public func set(route: TorRouteState) { routeCell.value = route }

  public func state() -> AsyncStream<TorState> { tor.observe() }

  public func route() -> AsyncStream<TorRouteState> { routeCell.observe() }

  public func networkChanges() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    changes.withLock { $0.append(continuation) }
    return stream
  }

  /// How many read `networkChanges()`.
  public var networkReaders: Int { changes.withLock { $0.count } }

  /// The default network is another one now.
  public func changeNetwork() {
    for reader in changes.withLock({ $0 }) { reader.yield() }
  }

  public func bridges() throws -> TorBridgeConfig {
    try recorded.read(\.bridges)()
  }

  public func applyBridges(_ config: TorBridgeConfig) async throws {
    try await recorded.record(.applyBridges(config), \.applyBridges)(config)
  }

  public func start() async throws {
    try await recorded.record(.start, \.start)()
  }

  public func release() async {
    await recorded.record(.release, \.release)()
  }

  public func reset() async {
    await recorded.record(.reset, \.reset)()
  }
}
