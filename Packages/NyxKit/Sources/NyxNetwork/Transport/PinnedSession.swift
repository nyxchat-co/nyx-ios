import Foundation
import NyxFoundation
import os

/// The app's HTTP and WebSocket session: the port of the OkHttp client nyx-android's
/// `NetworkModule` builds, with its pins, its timeouts, its headers and its logging interceptor.
///
/// It is a `URLSession` with `NetworkConfig.sessionConfiguration()` and a `PinningDelegate`, on a
/// serial delegate queue. ATS pins the same hosts declaratively (`NSPinnedDomains` in
/// `App/Info.plist`); the delegate checks them again (`ServerTrustPinning`), with the system's
/// default chain and hostname checks kept. The app builds one and keeps it for its lifetime, as
/// Android keeps one client.
///
/// No redirect is followed, for any request on it: the pins are checked for the pinned hosts only,
/// so a redirect would carry the request to a host nothing pins. The redirect response is the
/// request's response, which every caller handles as a status it does not accept. OkHttp follows
/// redirects by default, so Android's client does (`docs/parity.md`).
///
/// A WebSocket goes only to a `wss` URL whose host a pin names (`connect(to:)`): the delegate
/// leaves a host no pin names to default handling, so a mediator host that lost its pins, or a
/// build that names another one, would otherwise be dialled unpinned, and a `ws` URL has no TLS for
/// a pin to check, so it would carry the AUTH frame in the clear.
///
/// While the main account's route is Tor (`ClearnetGate`) it dials nothing, and the HTTP requests
/// of its `session` are the callers' to gate.
public final class PinnedSession: WebSocketConnecting, Sendable {
  /// The session. A request made on it is pinned and logged.
  public let session: URLSession

  private let delegate: PinningDelegate
  private let pinner: CertificatePinner
  private let requiresPinnedHost: Bool
  private let gate: ClearnetGate
  private let log: NyxLog

  /// The app's session: its pins (`ServerTrustPinning()`) and its configuration, whose WebSocket
  /// dials only a pinned host and only while `gate` is open.
  public convenience init(gate: ClearnetGate) {
    self.init(
      pinning: ServerTrustPinning(), configuration: NetworkConfig.sessionConfiguration(),
      gate: gate, requiresPinnedHost: true)
  }

  /// A session of its own for one short request beside the app's: it checks `pinning`'s pins,
  /// follows no redirect, keeps no cookie or cache, and its requests are over after `timeout`
  /// whatever happens. The caller invalidates it.
  public convenience init(pinning: ServerTrustPinning, endingAfter timeout: Duration) {
    let configuration = NetworkConfig.sessionConfiguration()
    configuration.timeoutIntervalForRequest = NetworkConfig.seconds(timeout)
    configuration.timeoutIntervalForResource = NetworkConfig.seconds(timeout)
    self.init(pinning: pinning, configuration: configuration)
  }

  /// A session that checks `pinning`'s pins, with `configuration`. A WebSocket dials a host no pin
  /// names only when `requiresPinnedHost` is false, which the tests' loopback servers need.
  init(
    pinning: ServerTrustPinning, configuration: URLSessionConfiguration,
    gate: ClearnetGate = ClearnetGate(torRoute: { false }),
    requiresPinnedHost: Bool = false, log: NyxLog = NyxLog(.network)
  ) {
    self.pinner = pinning.pinner
    self.gate = gate
    self.requiresPinnedHost = requiresPinnedHost
    self.log = log
    delegate = PinningDelegate(pinning: pinning, log: log)
    let queue = OperationQueue()
    queue.name = "com.nyx.nyxchat.network"
    queue.maxConcurrentOperationCount = 1
    session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
  }

  /// A WebSocket to `url`, already connecting: OkHttp's `newWebSocket`. A socket that is not `wss`,
  /// or to a host no pin names, or while the route is Tor, is refused: it fails at once, with
  /// nothing dialled.
  public func connect(to url: URL) -> any WebSocketTransport {
    if gate.isClosed {
      log.security("Refusing to dial: \(ClearnetRefusedError())")
      return FailedWebSocketTransport(reason: "All chats go through Tor")
    }
    if requiresPinnedHost, let refusal = refusal(for: url) {
      log.security("Refusing to dial \(url.host(percentEncoded: true) ?? "?"): \(refusal)")
      return FailedWebSocketTransport(reason: "Host not pinned")
    }
    return connect(to: url) { URLSessionWebSocketTransport(task: $0) }
  }

  /// Why a socket that has to be pinned may not be dialled at `url`, or nil when it may: the
  /// scheme is not `wss`, or no pin names the host, as the delegate reads the host of a challenge.
  /// The text names neither the path nor the query.
  func refusal(for url: URL) -> String? {
    guard url.scheme?.lowercased() == "wss" else { return "not a wss URL" }
    guard let host = url.host(percentEncoded: true), !pinner.findMatchingPins(host).isEmpty else {
      return "no pin names it"
    }
    return nil
  }

  /// A WebSocket to `url`, already connecting, over the transport `makeTransport` makes of its
  /// task: how a test gives the transport its own clock, ping interval, queue limit or log.
  func connect(
    to url: URL,
    transport makeTransport: (URLSessionWebSocketTask) -> URLSessionWebSocketTransport
  ) -> URLSessionWebSocketTransport {
    let transport = makeTransport(session.webSocketTask(with: url))
    delegate.reporter.observe(transport, taskIdentifier: transport.taskIdentifier)
    transport.start()
    return transport
  }

  /// Ends the HTTP calls in flight, the connectivity probe's among them, and closes the pooled
  /// connections, as the route turns to Tor.
  public func cancelInFlight() async {
    await session.endClearnetCalls()
  }

  /// Lets running tasks finish, then releases the session and its delegate. A session that is
  /// never invalidated lives as long as the process, which is what the app wants.
  public func invalidate() {
    session.finishTasksAndInvalidate()
  }
}

/// The delegate of `PinnedSession`: the server trust check of every connection
/// (`ServerTrustPinning`), the refusal of every redirect, the request log (`NetworkLogging`), and
/// the open, close and completion of each WebSocket task, reported to its
/// `URLSessionWebSocketTransport`.
final class PinningDelegate: NSObject, URLSessionWebSocketDelegate, Sendable {
  private let pinning: ServerTrustPinning
  private let log: NyxLog
  private let created = OSAllocatedUnfairLock(initialState: [Int: ContinuousClock.Instant]())

  /// The one that tells each WebSocket transport what its task did.
  let reporter = WebSocketTaskReporter()

  init(pinning: ServerTrustPinning, log: NyxLog) {
    self.pinning = pinning
    self.log = log
  }

  // MARK: - Server trust

  func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) ->
      Void
  ) {
    let space = challenge.protectionSpace
    guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = space.serverTrust
    else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    switch pinning.decide(host: space.host, trust: trust) {
    case .defaultHandling: completionHandler(.performDefaultHandling, nil)
    case .reject: completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }

  // MARK: - Redirects

  /// Refuses the redirect: the redirect response becomes the request's response.
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  // MARK: - Request log

  func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
    let now = ContinuousClock.now
    created.withLock { $0[task.taskIdentifier] = now }
    NetworkLogging.logRequest(task.originalRequest, log: log)
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didFinishCollecting metrics: URLSessionTaskMetrics
  ) {
    guard let response = metrics.transactionMetrics.last?.response as? HTTPURLResponse else {
      return
    }
    NetworkLogging.logResponse(
      response,
      to: task.originalRequest,
      duration: .seconds(metrics.taskInterval.duration),
      log: log
    )
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: (any Error)?
  ) {
    let start = created.withLock { $0.removeValue(forKey: task.taskIdentifier) }
    if let error {
      let duration = start.map { ContinuousClock.now - $0 } ?? .zero
      NetworkLogging.logFailure(task.originalRequest, error: error, duration: duration, log: log)
    }
    reporter.completed(task, error: error)
  }

  // MARK: - WebSocket

  func urlSession(
    _ session: URLSession,
    webSocketTask: URLSessionWebSocketTask,
    didOpenWithProtocol protocol: String?
  ) {
    reporter.opened(webSocketTask)
  }

  func urlSession(
    _ session: URLSession,
    webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
    reason: Data?
  ) {
    reporter.closed(webSocketTask, code: closeCode.rawValue, reason: reason)
  }
}
