import Foundation
import Network
import NyxOnion
import NyxProtocol
import os

/// The one factory of `URLSession`s that talk to the mediator's onion service:
/// the port of nyx-android's `TorHttp`. Every whistle request, WebSocket, blob transfer and
/// directory fetch over Tor is made on a session from here, and no other session may dial an onion
/// host (`OnionDialPolicy`, `OnionNameRefusal`).
///
/// What a session is:
/// - **Only through Tor.** Its proxy is the SOCKS5 port that `TorPorts.openPort` gave for its
///   isolation key (one key per whistle DID, one for the directory), so circuits are not shared
///   between keys. The proxy address is the IPv4 literal `127.0.0.1`, where navia-tor listens, so
///   no name is resolved to reach it. The proxy does not fail over (`allowFailover` is false): a
///   dead port is an error, and no request goes out by any other way.
/// - **Logged in.** The port wants a username and password (RFC 1929): the key the native client
///   knows the port by and the session's secret. A `ProxyConfiguration` carries the login for every
///   connection of its `URLSession`, and a session cannot be asked again per connection, so the
///   secret is read from the Tor session (`TorPorts.socksLogin`) as the session is built, handed to
///   the configuration and kept nowhere else. It is the secret of the Tor session that opened the
///   port: after a restart the old `TorSession` refuses every request and a new one reads the new
///   secret.
/// - **Remote DNS.** The onion name travels to the proxy as a name (SOCKS5 address type 3), which
///   Tor resolves; the system resolver is never asked. `URLSession` has no resolver hook, so there
///   is no tripwire as in Android's `Dns`: `TorHttpTests` reads the name off a SOCKS listener
///   instead.
/// - **Allow-listed.** `OnionDialPolicy` runs before a request is handed to the session: only
///   `http` or `ws` to a baked onion host on port 80, and only while the session that opened the
///   port still runs. Anything else is refused with an `OnionDialRefusedError`. Redirects are not
///   followed.
/// - **Alone.** Its own `URLSession`, no cookies, no cache, no credential store, nothing shared with
///   the app's pinned session.
/// - **Nothing of the phone.** Every request carries `User-Agent: nyx` and `Accept-Language: en`,
///   since CFNetwork's default agent and the locale would tell the operator the OS and the
///   language.
///
/// A session belongs to the Tor session that was running when it was made. After
/// `TorController.stop`, a wipe or a restart it refuses every request; make a new one. `release`
/// ends the sessions of a key the same way.
///
/// ATS: `http://<onion>` is cleartext to ATS, which the build allows for exactly the baked onion
/// hosts (`scripts/tor/onion_hosts.py`). The onion address authenticates the service and the Tor
/// circuit encrypts the stream.
public final class TorHttp: Sendable {
  /// The `User-Agent` of every request.
  public static let userAgent = "nyx"

  /// The `Accept-Language` of every request.
  public static let acceptLanguage = "en"

  /// How long a request may wait for its next bytes, which also bounds a connection that does not
  /// open: Android's connect and read timeouts, 60 s each.
  public static let requestTimeout: TimeInterval = 60

  private let ports: any TorPorts
  private let onionHosts: OnionHosts
  private let sessions = OSAllocatedUnfairLock(initialState: [String: [WeakSession]]())

  public init(ports: any TorPorts, onionHosts: OnionHosts) {
    self.ports = ports
    self.onionHosts = onionHosts
  }

  /// A session with the rules above for `isolationKey`. The key is any non-blank text, a whistle
  /// DID included: `TorController` maps it to the key the native client sees. Each distinct key
  /// holds one native port until `release`, and navia-tor allows 64 per session.
  ///
  /// `webSocketObserver` is told what each WebSocket task of the session does, for a caller that
  /// wraps the task in a transport of its own.
  ///
  /// - Throws: `TorNotRunningError` when Tor does not run, `TorIsolationKeyError` for a blank key,
  ///   `TorEngineError` when the native client refuses the port (`too_many_ports`, ...).
  public func session(
    for isolationKey: String, webSocketObserver: (any TorWebSocketObserver)? = nil
  ) async throws -> TorSession {
    guard !AndroidText.isBlank(isolationKey) else { throw TorIsolationKeyError() }
    let port = try await ports.openPort(isolationKey: isolationKey)
    let session = try TorSession(
      port: port, login: try ports.socksLogin(port), ports: ports, onionHosts: onionHosts,
      webSocketObserver: webSocketObserver)
    sessions.withLock { sessions in
      sessions[isolationKey, default: []].removeAll { $0.value == nil }
      sessions[isolationKey, default: []].append(WeakSession(value: session))
    }
    return session
  }

  /// Gives back the port of `isolationKey` and ends the sessions made for it: their running tasks
  /// are cancelled and they take no more requests. The owner of a key calls it when the whistle
  /// (or the directory view) is closed.
  public func release(_ isolationKey: String) {
    ports.closePort(isolationKey: isolationKey)
    let ended = sessions.withLock { $0.removeValue(forKey: isolationKey) ?? [] }
    for session in ended { session.value?.end() }
  }

  private struct WeakSession: Sendable {
    weak var value: TorSession?
  }
}

/// A `URLSession` of one isolation key, with the rules of `TorHttp` applied to every request made
/// through it. Make one with `TorHttp.session(for:)`.
public final class TorSession: Sendable {
  /// The port this session dials through.
  public let port: TorPort

  /// The session, for the tests that check how it is built. Requests go through `data(for:)` and
  /// `webSocketTask(with:)`, which apply the rules first.
  let urlSession: URLSession

  private let ports: any TorPorts
  private let onionHosts: OnionHosts
  private let ended = OSAllocatedUnfairLock(initialState: false)

  init(
    port: TorPort, login: TorSocksLogin, ports: any TorPorts, onionHosts: OnionHosts,
    webSocketObserver: (any TorWebSocketObserver)? = nil
  ) throws {
    self.port = port
    self.ports = ports
    self.onionHosts = onionHosts
    urlSession = URLSession(
      configuration: try Self.configuration(port: port, login: login),
      delegate: TorSessionDelegate(observer: webSocketObserver), delegateQueue: nil)
  }

  /// `request`, answered over Tor.
  ///
  /// - Throws: `OnionDialRefusedError` before any connection when the request may not go to Tor,
  ///   otherwise what `URLSession` throws. A 3xx is the response, never followed.
  public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    try await urlSession.data(for: try prepare(request))
  }

  /// `request`, answered over Tor, with its body not yet read: the caller cancels the returned
  /// body's task once it has read what it wants.
  ///
  /// - Throws: `OnionDialRefusedError` before any connection when the request may not go to Tor,
  ///   otherwise what `URLSession` throws. A 3xx is the response, never followed.
  public func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
    try await urlSession.bytes(for: try prepare(request))
  }

  /// A WebSocket to `url` (`ws://<onion>/...`), not yet resumed.
  ///
  /// - Throws: `OnionDialRefusedError` when the URL may not go to Tor.
  public func webSocketTask(with url: URL) throws -> URLSessionWebSocketTask {
    urlSession.webSocketTask(with: try prepare(URLRequest(url: url)))
  }

  /// Ends the session: its running tasks are cancelled and it refuses every later request. The
  /// `URLSession` itself is not invalidated, since a task made after that raises: it goes away
  /// with its last reference.
  func end() {
    ended.withLock { $0 = true }
    urlSession.getAllTasks { tasks in
      for task in tasks { task.cancel() }
    }
  }

  deinit {
    urlSession.finishTasksAndInvalidate()
  }

  /// `request` with the fixed headers, after the policy and the session check.
  ///
  /// - Throws: `OnionDialRefusedError`.
  func prepare(_ request: URLRequest) throws -> URLRequest {
    guard let url = request.url else {
      throw OnionDialRefusedError(reason: "the request has no URL")
    }
    if let reason = OnionDialPolicy.refusal(for: url, hosts: onionHosts) {
      throw OnionDialRefusedError(reason: reason)
    }
    guard ports.isCurrent(port), !ended.withLock({ $0 }) else {
      throw OnionDialRefusedError(reason: "the Tor session of this client has ended")
    }
    var prepared = request
    prepared.setValue(TorHttp.userAgent, forHTTPHeaderField: "User-Agent")
    prepared.setValue(TorHttp.acceptLanguage, forHTTPHeaderField: "Accept-Language")
    return prepared
  }

  /// The configuration of a session over `port`, whose connections log in with `login`.
  ///
  /// - Throws: `TorNotRunningError` when `port` is no port, so no session dials direct.
  static func configuration(port: TorPort, login: TorSocksLogin) throws -> URLSessionConfiguration {
    guard port.number != 0, let proxyPort = NWEndpoint.Port(rawValue: port.number) else {
      throw TorNotRunningError()
    }
    let configuration = URLSessionConfiguration.ephemeral
    var proxy = ProxyConfiguration(
      socksv5Proxy: .hostPort(host: .ipv4(.loopback), port: proxyPort))
    // A dead proxy is an error: the connection never goes direct
    proxy.allowFailover = false
    proxy.applyCredential(username: login.username, password: login.password)
    configuration.proxyConfigurations = [proxy]
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    configuration.timeoutIntervalForRequest = TorHttp.requestTimeout
    configuration.waitsForConnectivity = false
    configuration.httpShouldUsePipelining = false
    configuration.httpAdditionalHeaders = [
      "User-Agent": TorHttp.userAgent, "Accept-Language": TorHttp.acceptLanguage,
    ]
    return configuration
  }
}

/// What a `TorSession` tells its owner about the WebSocket tasks it made, for an owner that wraps
/// a task in a transport of its own. The calls come on the session's delegate queue.
public protocol TorWebSocketObserver: Sendable {
  func opened(_ task: URLSessionTask)
  func closed(_ task: URLSessionTask, code: Int, reason: Data?)
  func completed(_ task: URLSessionTask, error: (any Error)?)
}

/// Answers every redirect with no new request, so the 3xx is the response: not even to another
/// baked host, which would be a second request nothing has checked. It also passes the WebSocket
/// tasks' open, close and completion to the observer.
private final class TorSessionDelegate: NSObject, URLSessionWebSocketDelegate, Sendable {
  private let observer: (any TorWebSocketObserver)?

  init(observer: (any TorWebSocketObserver)?) {
    self.observer = observer
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didOpenWithProtocol protocol: String?
  ) {
    observer?.opened(webSocketTask)
  }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
  ) {
    observer?.closed(webSocketTask, code: closeCode.rawValue, reason: reason)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    observer?.completed(task, error: error)
  }
}

/// `TorSession` refused a request before a connection was made. The message holds the reason,
/// never the URL.
public struct OnionDialRefusedError: Error, Sendable, Equatable, CustomStringConvertible {
  public let reason: String

  public var description: String { "Onion request refused: \(reason)" }
}
