import Foundation
import NyxDomain
import os

/// `TorRepository` over the `TorController` and the `TorBridgeStore`: the controller's status in
/// the words of the settings screen, and the bridge choice checked with the same
/// `TorBridgeSetting.Webtunnel.parse` the controller starts with, so a line saved here is a line it
/// accepts. One instance serves one opening of the screen, and its hold is its own.
public struct TorRepositoryImpl: TorRepository {
  private let controller: TorController
  private let store: TorBridgeStore
  private let hold = TorHold.settings(UUID())

  public init(controller: TorController, store: TorBridgeStore) {
    self.controller = controller
    self.store = store
  }

  public func state() -> AsyncStream<TorState> {
    let updates = controller.statusUpdates()
    let routes = controller.routeUpdates()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let latest = OSAllocatedUnfairLock(initialState: (status: TorStatus.off, offline: false))
      // The route moves without the state moving: only a new state is passed on
      let sent = OSAllocatedUnfairLock<TorState?>(initialState: nil)
      @Sendable func send(_ state: TorState) {
        guard
          sent.withLock({
            let changed = $0 != state
            $0 = state
            return changed
          })
        else { return }
        continuation.yield(state)
      }
      let forwarding = Task {
        await withTaskGroup(of: Void.self) { group in
          group.addTask {
            for await status in updates {
              let offline = latest.withLock {
                $0.status = status
                return $0.offline
              }
              send(Self.state(of: status, offline: offline))
            }
          }
          group.addTask {
            for await route in routes {
              let status = latest.withLock {
                $0.offline = route.offline
                return $0.status
              }
              send(Self.state(of: status, offline: route.offline))
            }
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in forwarding.cancel() }
    }
  }

  public func route() -> AsyncStream<TorRouteState> {
    let routes = controller.routeUpdates()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let forwarding = Task {
        for await route in routes { continuation.yield(Self.routeState(of: route)) }
        continuation.finish()
      }
      continuation.onTermination = { _ in forwarding.cancel() }
    }
  }

  public func networkChanges() -> AsyncStream<Void> { controller.networkChanges() }

  public func bridges() throws -> TorBridgeConfig {
    let choice: TorBridgeChoice
    do {
      choice = try store.current()
    } catch is UnreadableBridgeChoiceError {
      throw UnreadableTorBridgesError()
    }
    return TorBridgeConfig(webtunnelLines: choice.webtunnel?.lines.joined(separator: "\n") ?? "")
  }

  public func applyBridges(_ config: TorBridgeConfig) async throws {
    let choice: TorBridgeChoice
    do {
      choice = TorBridgeChoice(
        webtunnel: config.lineCount == 0 ? nil : try .parse(config.webtunnelLines))
    } catch is InvalidBridgeLineError {
      throw InvalidTorBridgesError()
    }
    try store.save(choice)
    try await controller.reroute(choice)
  }

  public func start() async throws {
    // The screen that asks is on show: a flag left by an earlier background must not put the new
    // client to sleep
    await controller.setDormant(false)
    try await controller.start(choice: { [store] in try store.current() }, hold: hold)
  }

  public func release() async {
    await controller.release(hold)
  }

  public func reset() async {
    await controller.wipe()
  }

  static func state(of status: TorStatus, offline: Bool) -> TorState {
    switch status {
    case .off: .off
    case .bootstrapping(let percent): .connecting(percent: percent)
    case .ready: .connected
    case .failed(let code): .failed(failure(of: code, offline: offline))
    }
  }

  static func routeState(of route: TorRoute) -> TorRouteState {
    let via: TorVia =
      switch route.via {
      case .none, .some(.none): .direct
      case .snowflake?: .snowflake
      case .webtunnel?: .webtunnel
      }
    return TorRouteState(
      via: via, offline: route.offline, unreachable: route.unreachable)
  }

  /// `offline` is Arti's "no TCP connection succeeded": it is the phone being offline only when
  /// the phone says so, and a block on this network otherwise.
  static func failure(of code: String, offline: Bool) -> TorFailure {
    switch code {
    case "offline": offline ? .offline : .blocked
    case "filtered", "cant_reach_tor", "cant_bootstrap", "bootstrap_failed", "blocked": .blocked
    case "clock_skewed": .clockSkewed
    case "invalid_bridge_line", "pt_start_failed", "unsupported_transport", "listen_failed",
      "invalid_config":
      .bridge
    case "no_onion_hosts", "library_unavailable", "client_init": .unavailable
    default: .other
    }
  }
}
