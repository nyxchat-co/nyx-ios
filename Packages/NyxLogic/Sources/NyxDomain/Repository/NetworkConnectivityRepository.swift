/// Watches the device's network connectivity.
public protocol NetworkConnectivityRepository: Sendable {
  /// The connectivity now: no interface, a poor connection, or full connectivity.
  var networkStatus: NetworkStatus { get }

  /// `networkStatus` and every change to it.
  ///
  /// Hot: each stream starts with the current value and then yields every change, until the
  /// caller stops iterating.
  func observeNetworkStatus() -> AsyncStream<NetworkStatus>

  /// True only while `networkStatus` is `NetworkStatus.connected`.
  var isConnected: Bool { get }

  /// `isConnected` and every change to it.
  ///
  /// Hot: each stream starts with the current value and then yields every change, until the
  /// caller stops iterating.
  func observeIsConnected() -> AsyncStream<Bool>

  /// Starts watching the connectivity, when the app becomes active.
  func startMonitoring() async throws

  /// Stops watching the connectivity, when the app becomes inactive, to save resources.
  func stopMonitoring() async throws
}
