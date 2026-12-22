import Foundation
import Network
import NyxNavia
import UIKit
import os

/// One moment of the app's lifecycle the liveness monitor acts on.
public enum AppLifecycleEvent: Sendable, Equatable {
  /// The app came to the foreground: Android's `ON_START` of the process.
  case start

  /// The app left the foreground: Android's `ON_STOP` of the process.
  case stop

  /// The background task begun at `stop` ran out of time, and the process is about to be
  /// suspended. Android has no such moment: its process keeps running in the background.
  case backgroundTimeExpired
}

/// Where the liveness monitor hears the app's lifecycle from: `UIApplication` in the app, a fake in
/// tests.
public protocol AppLifecycleSource: Sendable {
  /// Calls `onEvent(.start)` once at the start when the app is in the foreground already, as a
  /// lifecycle observer added to a started process is, then each event as it happens, for the life
  /// of the process.
  func observe(_ onEvent: @escaping @Sendable (AppLifecycleEvent) -> Void)
}

/// The app's `AppLifecycleSource`: the foreground and background of `ApplicationProcessLifecycle`,
/// which owns the `UIApplication` notifications, as `.start` and `.stop`. Each `.stop` begins a
/// background task, so a socket opened in the foreground carries on for the time iOS grants; its
/// expiry is `.backgroundTimeExpired`, and the task ends then or at the next `.start`.
public struct ApplicationLifecycleSource: AppLifecycleSource {
  public init() {}

  public func observe(_ onEvent: @escaping @Sendable (AppLifecycleEvent) -> Void) {
    let backgroundTask = BackgroundTask()
    // ApplicationProcessLifecycle reports on the main thread, where UIApplication may be read.
    ApplicationProcessLifecycle().observe { inForeground in
      MainActor.assumeIsolated {
        if inForeground {
          backgroundTask.end()
          onEvent(.start)
        } else {
          onEvent(.stop)
          backgroundTask.begin { onEvent(.backgroundTimeExpired) }
        }
      }
    }
  }
}

/// The background task of one spell in the background.
@MainActor
private final class BackgroundTask: Sendable {
  private var identifier = UIBackgroundTaskIdentifier.invalid

  nonisolated init() {}

  /// Begins the task, ending any still running; `onExpiry` runs when its time is up, and the task
  /// ends right after.
  func begin(onExpiry: @escaping @Sendable () -> Void) {
    end()
    identifier = UIApplication.shared.beginBackgroundTask(withName: "Mediator socket") {
      MainActor.assumeIsolated {
        onExpiry()
        self.end()
      }
    }
  }

  /// Ends the task, when one is running.
  func end() {
    guard identifier != .invalid else { return }
    UIApplication.shared.endBackgroundTask(identifier)
    identifier = .invalid
  }
}

/// Receives the reports of the device's default network, each network by a handle of its own:
/// Android's `ConnectivityManager.NetworkCallback` registered as the default-network callback.
protocol DefaultNetworkCallback: AnyObject, Sendable {
  /// `network` is the new default network.
  func onAvailable(_ network: Int64)

  /// `network`, a default network reported earlier, is gone.
  func onLost(_ network: Int64)

  /// The system started or stopped withholding `network` from this app.
  func onBlockedStatusChanged(_ network: Int64, blocked: Bool)
}

/// Where the liveness monitor hears the default network from: an `NWPathMonitor` in the app, a
/// fake in tests. Android's `registerDefaultNetworkCallback` and `unregisterNetworkCallback`.
protocol DefaultNetworkSource: Sendable {
  /// Starts reporting to `callback`: the current default network as soon as the system reports
  /// it, each change after that, one report at a time.
  func register(_ callback: any DefaultNetworkCallback)

  /// Stops reporting to `callback`.
  func unregister(_ callback: any DefaultNetworkCallback)
}

/// What tells one default network from another on iOS, where a path carries no handle of its own:
/// the interface a new connection takes, and the gateways of the path. Android's
/// `ConnectivityManager` gives each network a `Network` handle of its own, so a move from one Wi-Fi
/// to another is a new network there even though both use the same interface.
struct DefaultNetworkIdentity: Sendable, Equatable {
  /// The interface's name, such as `en0`.
  var interface: String

  /// The interface's index in the system.
  var index: Int

  /// The interface's type.
  var type: NWInterface.InterfaceType

  /// The path's gateways (`NWPath.gateways`); empty while the system reports none.
  var gateways: Set<NWEndpoint>

  init(
    interface: String, index: Int = 0, type: NWInterface.InterfaceType = .other,
    gateways: Set<NWEndpoint> = []
  ) {
    self.interface = interface
    self.index = index
    self.type = type
    self.gateways = gateways
  }

  /// True when `other`, a later reading, is still this network: the same interface (name, index
  /// and type), and gateways that are not wholly different. A path with no gateways yet, or one
  /// that gains or loses a gateway while keeping another (an IPv6 router coming up beside the IPv4
  /// one), stays the same network; a path whose gateways share none with this one is another.
  func isSameNetwork(as other: Self) -> Bool {
    guard interface == other.interface, index == other.index, type == other.type else {
      return false
    }
    return gateways.isEmpty || other.gateways.isEmpty || !gateways.isDisjoint(with: other.gateways)
  }

  /// This network as `other`, a later reading of it, shows it: its gateways, unless `other` has
  /// none, so a path that briefly reports none does not hide a move to a network with others.
  func updated(by other: Self) -> Self {
    var updated = self
    if !other.gateways.isEmpty { updated.gateways = other.gateways }
    return updated
  }
}

/// What the default-network tracking reads from one network path.
struct DefaultPathReading: Sendable, Equatable {
  /// True when the path is satisfied, or will be once a connection brings it up.
  var usable: Bool

  /// True when the path is unsatisfied because the system withholds it from this app
  /// (`NetworkPathReading.isBlockedForThisApp`).
  var blocked: Bool

  /// The network of the path's first interface, the one a new connection takes, or nil when it
  /// has none.
  var network: DefaultNetworkIdentity?

  init(usable: Bool, blocked: Bool, network: DefaultNetworkIdentity?) {
    self.usable = usable
    self.blocked = blocked
    self.network = network
  }

  /// The reading of `path`.
  init(_ path: NWPath) {
    let reading = NetworkPathReading(path)
    self.init(
      usable: reading.status != .unsatisfied, blocked: reading.isBlockedForThisApp,
      network: path.availableInterfaces.first.map { first in
        DefaultNetworkIdentity(
          interface: first.name, index: first.index, type: first.type,
          gateways: Set(path.gateways))
      })
  }
}

/// Turns the successive paths of an `NWPathMonitor` into the default-network reports Android's
/// `ConnectivityManager` makes, which iOS has no API for.
///
/// - A usable path of another network than the current default network's
///   (`DefaultNetworkIdentity.isSameNetwork`), or with no current one, is a new default network:
///   `onAvailable` with a new handle, then its blocked status, false, as Android reports one right
///   after every `onAvailable`.
/// - A path the system withholds from the app blocks the current default network, and one that is
///   usable again on the same network lifts the block. With no current one, it is a new default
///   network that is blocked.
/// - Any other unusable path loses the current default network.
struct DefaultNetworkTracker: Sendable {
  /// One report, in the order it is made.
  enum Report: Sendable, Equatable {
    case available(Int64)
    case lost(Int64)
    case blockedStatusChanged(Int64, blocked: Bool)
  }

  /// The handle of the current default network, or nil when there is none.
  private(set) var current: Int64?
  private var currentNetwork: DefaultNetworkIdentity?
  private var currentBlocked = false
  private var lastHandle: Int64 = 0

  /// Forgets the current default network, so the next path reports one afresh. Handles are not
  /// reused.
  mutating func reset() {
    current = nil
    currentNetwork = nil
    currentBlocked = false
  }

  /// The reports `reading`, the next path, makes.
  mutating func update(_ reading: DefaultPathReading) -> [Report] {
    if reading.usable {
      guard let current, isCurrentNetwork(reading.network) else {
        return newNetwork(reading.network, blocked: false)
      }
      if let network = reading.network { currentNetwork = currentNetwork?.updated(by: network) }
      guard currentBlocked else { return [] }
      currentBlocked = false
      return [.blockedStatusChanged(current, blocked: false)]
    }
    if reading.blocked {
      guard let current else { return newNetwork(reading.network, blocked: true) }
      guard !currentBlocked else { return [] }
      currentBlocked = true
      return [.blockedStatusChanged(current, blocked: true)]
    }
    guard let lost = current else { return [] }
    reset()
    return [.lost(lost)]
  }

  private func isCurrentNetwork(_ network: DefaultNetworkIdentity?) -> Bool {
    switch (currentNetwork, network) {
    case (nil, nil): true
    case (let current?, let network?): current.isSameNetwork(as: network)
    default: false
    }
  }

  private mutating func newNetwork(_ network: DefaultNetworkIdentity?, blocked: Bool) -> [Report] {
    lastHandle += 1
    current = lastHandle
    currentNetwork = network
    currentBlocked = blocked
    return [.available(lastHandle), .blockedStatusChanged(lastHandle, blocked: blocked)]
  }
}

/// The app's `DefaultNetworkSource`: an `NWPathMonitor` of every interface, its paths turned into
/// reports by `DefaultNetworkTracker`. A monitor cannot start again once cancelled, so each
/// registration makes a new one, and starts from no default network.
final class PathMonitorDefaultNetworkSource: DefaultNetworkSource {
  private struct State: @unchecked Sendable {
    // NWPathMonitor is used under this lock only, and its handler on `queue`
    var monitor: NWPathMonitor?
    var tracker = DefaultNetworkTracker()
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let queue = DispatchQueue(label: "com.nyx.nyxchat.network.default")

  func register(_ callback: any DefaultNetworkCallback) {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self, weak monitor] path in
      let reading = DefaultPathReading(path)
      let source = monitor.map(ObjectIdentifier.init)
      let reports: [DefaultNetworkTracker.Report]? = self?.state.withLock { state in
        // A path of a monitor that was replaced or stopped reports nothing.
        guard let source, state.monitor.map(ObjectIdentifier.init) == source else { return nil }
        return state.tracker.update(reading)
      }
      for report in reports ?? [] {
        switch report {
        case .available(let network):
          let type =
            switch reading.network?.type {
            case nil: 0
            case .wifi?: 1
            case .cellular?: 2
            case .wiredEthernet?: 3
            default: 5
            }
          Diag.event(.netChange, (.type, type))
          callback.onAvailable(network)
        case .lost(let network):
          Diag.event(.netOffline)
          callback.onLost(network)
        case .blockedStatusChanged(let network, let blocked):
          callback.onBlockedStatusChanged(network, blocked: blocked)
        }
      }
    }
    let previous = state.withLock { state in
      defer {
        state.monitor = monitor
        state.tracker.reset()
      }
      return state.monitor
    }
    previous?.cancel()
    monitor.start(queue: queue)
  }

  func unregister(_ callback: any DefaultNetworkCallback) {
    let monitor = state.withLock { state in
      defer { state.monitor = nil }
      return state.monitor
    }
    monitor?.cancel()
  }
}
