/// The Tor client as the controller uses it: navia-tor's `TorManager`, without its types. The one
/// implementation, `UniffiTorEngine`, is a thin shell over the native library, so the rest of this
/// module, and its tests, work on this protocol.
///
/// Every failure of the library leaves as a `TorEngineError` with its fixed code.
protocol TorEngine: Sendable {
  /// Starts the client and returns; bootstrapping goes on in the background. Errors leave nothing
  /// started.
  func start(_ config: TorStartConfig) async throws

  /// `listener` on every change of the client's status, and at once with the current one. It may
  /// be called from any thread. Nil removes it.
  func setStatusListener(_ listener: (@Sendable (TorStatus) -> Void)?) throws

  /// The loopback SOCKS5 port of `isolationKey`'s own isolated client; the same key gives the same
  /// port until closed. A key is 1 to 256 bytes and a session holds 64 ports
  /// (`invalid_isolation_key`, `too_many_ports`).
  func openPort(isolationKey: String) async throws -> UInt16

  func closePort(isolationKey: String) throws

  /// The password of every SOCKS5 port of the running session: 64 lowercase hex characters, new on
  /// every start and gone with `stop` and `wipe`. The username of a connection is the isolation key
  /// the port was opened with. The caller hands it to one connection and drops it: it is never kept
  /// or logged (`not_started` without a session).
  func proxySecret() throws -> String

  /// Soft-dormant on background, awake on resume; nothing without a session.
  func setDormant(_ dormant: Bool) throws

  /// Ends the session and keeps the state on disk.
  func stop() async throws

  /// Ends the session and deletes the directories of the last start.
  func wipe() async throws

  /// The same for a process that has not started Tor.
  func wipePaths(stateDir: String, cacheDir: String) async throws

  /// The built-in Snowflake lines, for `TorStartConfig.bridgeLines`.
  func builtinSnowflakeBridgeLines() throws -> [String]
}

/// A pluggable transport the app runs, and the loopback port of its SOCKS5 listener: navia-tor's
/// `PtEndpoint`.
struct BridgeEndpoint: Sendable, Equatable {
  let transport: String
  let port: UInt16
}

/// What the client starts with. `description` gives counts only: the onion hosts and bridge lines
/// are not to be read from a log line.
struct TorStartConfig: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
  let stateDir: String
  let cacheDir: String
  let onionHosts: [String]
  let bridgeLines: [String]
  let endpoints: [BridgeEndpoint]

  var description: String {
    "TorStartConfig(onionHosts=\(onionHosts.count), bridgeLines=\(bridgeLines.count), "
      + "endpoints=\(endpoints.count))"
  }

  var customMirror: Mirror { Mirror(self, children: []) }
}

/// The native client refused a call. `code` is its stable code (`client_init`, `too_many_ports`, ...)
/// and the whole message: the text of a native error is never copied, since Arti's own messages
/// can name onion hosts, bridge addresses or relays.
public struct TorEngineError: Error, Sendable, Equatable, CustomStringConvertible {
  public let code: String

  public var description: String { code }
}
