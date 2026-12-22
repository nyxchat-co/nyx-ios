import Foundation

/// Which routes a session tries, and in which order. Pure: the controller supplies the memory and
/// the time.
enum TorRoutePolicy {
  /// Nyx never leaves a direct connection on a timer, so direct is tried again at these moments
  /// only.
  enum Trigger: Equatable {
    /// The first start of this process: direct is tried again.
    case coldStart
    /// Any later start in this process.
    case start
    /// A session started only for a wake pass: it uses the remembered route and never probes.
    case wakeOnly
    /// The default network changed.
    case networkChanged
    /// Every route of the last round failed.
    case round
  }

  /// A new network may try direct again only this long after direct last failed.
  static let networkProbeFloorMs: Int64 = 10 * 60_000

  /// The routes in the order they are tried. Saved webtunnel lines are the only route: they never
  /// fall back to direct or Snowflake.
  static func ladder(
    choice: TorBridgeChoice, memory: TorBridgeMemory?, trigger: Trigger, nowMs: Int64
  ) -> [TorBridgeSetting] {
    let bridge = choice.bridge
    if choice.webtunnel != nil { return [bridge] }
    guard let memory else { return [.none, bridge] }
    let directFirst =
      switch trigger {
      case .coldStart: true
      case .start, .wakeOnly, .round: false
      // a blocked-at time in the future means the clock was set back
      case .networkChanged:
        memory.blockedAt > nowMs || nowMs >= memory.blockedAt + networkProbeFloorMs
      }
    return directFirst ? [.none, bridge] : [bridge, .none]
  }

  /// The memory after `route` reached `ready`. A bridge that worked after a blocked direct is
  /// worth remembering; direct that worked forgets it.
  static func memoryAfterReady(
    route: TorBridgeSetting, choice: TorBridgeChoice, directFailed: Bool,
    memory: TorBridgeMemory?, nowMs: Int64
  ) -> TorBridgeMemory? {
    if route == .none { return nil }
    if memory != nil || !directFailed { return memory }
    return TorBridgeMemory(blockedAt: nowMs)
  }

  /// The memory after direct was judged blocked: without one nothing is written, as a dead network
  /// teaches nothing.
  static func memoryAfterDirectBlocked(memory: TorBridgeMemory?, nowMs: Int64)
    -> TorBridgeMemory?
  {
    memory.map { _ in TorBridgeMemory(blockedAt: nowMs) }
  }
}
