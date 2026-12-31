import Foundation
import Network
import os

/// One reading of the app's network path: what nyx-android's `NetworkConnectivityRepositoryImpl`
/// reads from `ConnectivityManager` at each check, the active network, its capabilities and the
/// blocked networks, here from an `NWPath`; and what its `PlatformDownloadConditions` reads of the
/// default network's cost.
public struct NetworkPathReading: Sendable, Equatable {
  /// The path's status, as `NWPath.Status`.
  public enum Status: Sendable, Equatable {
    /// Usable: the system has a route to the internet.
    case satisfied
    /// Not usable: no network, or none this app may use.
    case unsatisfied
    /// Usable once a connection brings it up, as an on-demand VPN does. Neither validated nor
    /// down, so the check falls back to the HTTP request.
    case requiresConnection
  }

  /// The path's status.
  public var status: Status

  /// True when the system withholds the path from this app rather than the device having none:
  /// unsatisfied for a reason other than `notAvailable`, as cellular data turned off for the app,
  /// Wi-Fi denied to it, or a VPN the app's traffic must take that is down. Android's
  /// `isBlockedForThisApp`.
  public var isBlockedForThisApp: Bool

  /// True when the path is not unsatisfied and runs over an interface other than loopback.
  public var hasInterface: Bool

  /// True when the path uses an interface the system considers expensive: cellular, or a
  /// personal hotspot. `NWPath.isExpensive`.
  public var isExpensive: Bool

  /// True when the path is in Low Data Mode. `NWPath.isConstrained`.
  public var isConstrained: Bool

  /// True when the system reports the path usable.
  public var isValidated: Bool { status == .satisfied }

  public init(
    status: Status, isBlockedForThisApp: Bool, hasInterface: Bool, isExpensive: Bool = false,
    isConstrained: Bool = false
  ) {
    self.status = status
    self.isBlockedForThisApp = isBlockedForThisApp
    self.hasInterface = hasInterface
    self.isExpensive = isExpensive
    self.isConstrained = isConstrained
  }

  /// The reading of a path of `status`, unsatisfied for `reason`, over `interfaces`, expensive
  /// and constrained as `isExpensive` and `isConstrained` say.
  ///
  /// Every interface but loopback counts: Wi-Fi, cellular, wired Ethernet, and `other`, which a
  /// VPN's tunnel is, so a path over a VPN counts as Android's VPN network over Wi-Fi does.
  init(
    status: NWPath.Status,
    reason: NWPath.UnsatisfiedReason,
    interfaces: [NWInterface.InterfaceType],
    isExpensive: Bool = false,
    isConstrained: Bool = false
  ) {
    let mapped: Status
    switch status {
    case .satisfied: mapped = .satisfied
    case .requiresConnection: mapped = .requiresConnection
    case .unsatisfied: mapped = .unsatisfied
    @unknown default: mapped = .unsatisfied
    }
    let blocked: Bool
    switch reason {
    case .cellularDenied, .wifiDenied, .localNetworkDenied, .vpnInactive: blocked = true
    case .notAvailable: blocked = false
    @unknown default: blocked = false
    }
    self.init(
      status: mapped,
      isBlockedForThisApp: mapped == .unsatisfied && blocked,
      hasInterface: mapped != .unsatisfied && interfaces.contains { $0 != .loopback },
      isExpensive: isExpensive,
      isConstrained: isConstrained
    )
  }

  /// The reading of `path`.
  init(_ path: NWPath) {
    self.init(
      status: path.status,
      reason: path.unsatisfiedReason,
      interfaces: path.availableInterfaces.map(\.type),
      isExpensive: path.isExpensive,
      isConstrained: path.isConstrained
    )
  }

  /// The status and the two flags, for a debug line.
  var summary: String {
    "\(status), blocked: \(isBlockedForThisApp), interface: \(hasInterface)"
  }
}

/// Where the connectivity repository and the attachment transfers read the network path from: an
/// `NWPathMonitor` in the app, a fake in tests. Android's `ConnectivityManager` with its registered
/// `NetworkCallback`.
public protocol NetworkPathSource: Sendable {
  /// Starts watching the path, calling `onUpdate` on each change of it, the first path included.
  /// A source that is watching already starts over.
  func start(onUpdate: @escaping @Sendable () -> Void)

  /// Stops watching. The last path read stays `currentPath`.
  func stop()

  /// The last path read, or nil before the first.
  var currentPath: NetworkPathReading? { get }
}

/// The app's `NetworkPathSource`: an `NWPathMonitor` of every interface, VPNs included, as Android
/// listens to every network with internet capability, VPNs included. A monitor cannot start again
/// once cancelled, so each start makes a new one.
public final class NWPathMonitorSource: NetworkPathSource {
  private struct State: @unchecked Sendable {
    // NWPathMonitor is used under this lock only, and its handler on `queue`
    var monitor: NWPathMonitor?
    var latest: NetworkPathReading?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let queue = DispatchQueue(label: "com.nyx.nyxchat.network.path")

  public init() {}

  public func start(onUpdate: @escaping @Sendable () -> Void) {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      self?.state.withLock { $0.latest = NetworkPathReading(path) }
      onUpdate()
    }
    let previous = state.withLock { state in
      defer { state.monitor = monitor }
      return state.monitor
    }
    previous?.cancel()
    monitor.start(queue: queue)
  }

  public func stop() {
    let monitor = state.withLock { state in
      defer { state.monitor = nil }
      return state.monitor
    }
    monitor?.cancel()
  }

  public var currentPath: NetworkPathReading? { state.withLock { $0.latest } }
}

/// An element at each change of the network path: this device may be on another network.
public enum NetworkPathChanges {
  public static func stream(
    from source: any NetworkPathSource = NWPathMonitorSource()
  ) -> AsyncStream<Void> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let seen = OSAllocatedUnfairLock(initialState: false)
      source.start {
        // The first report after a start is not a change
        let changed = seen.withLock { seen in
          defer { seen = true }
          return seen
        }
        if changed { continuation.yield() }
      }
      continuation.onTermination = { _ in source.stop() }
    }
  }
}
