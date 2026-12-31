/// The Tor client and its bridge choice, for the Tor settings screen: nyx-android's
/// `TorRepository`.
public protocol TorRepository: Sendable {
  /// Where Tor stands now, then every change.
  func state() -> AsyncStream<TorState>

  /// The saved bridge choice.
  ///
  /// - Throws: `UnreadableTorBridgesError` when saved lines cannot be read by this build, and what
  ///   the preferences throw when the choice cannot be read; a choice that cannot be read is not
  ///   read as "no bridge".
  func bridges() throws -> TorBridgeConfig

  /// The route of the client now, then every change.
  func route() -> AsyncStream<TorRouteState>

  /// Yields each time the phone's default network is now another one, while it is read.
  func networkChanges() -> AsyncStream<Void>

  /// Checks and saves `config`, and hands it to a running client: one on a route that the new
  /// choice allows keeps it. Blank text means no webtunnel lines.
  ///
  /// - Throws: `InvalidTorBridgesError` when the text holds a line that is not a webtunnel line,
  ///   and what the preferences throw when the write is refused; nothing is saved then.
  func applyBridges(_ config: TorBridgeConfig) async throws

  /// Starts Tor with the saved bridge choice, awake. Returns while it bootstraps.
  func start() async throws

  /// The Tor screen is left: ends what its `start` asked for. Tor stops when nothing else needs
  /// it, and goes on for a whistle that is not closed or the organisations' list.
  func release() async

  /// Stops Tor and deletes what it saved on this phone. The bridge choice stays.
  func reset() async
}
