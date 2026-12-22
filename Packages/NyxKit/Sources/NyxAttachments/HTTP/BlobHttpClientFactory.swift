import Foundation
import NyxFoundation
import NyxNetwork
import NyxOnion
import Security
import os

/// Builds the blob HTTP client's own session (`docs/protocols/attachments.md`, "Mediator control
/// frames and transport").
///
/// It shares nothing with the app's `PinnedSession`, whose delegate writes every request's origin
/// and headers to the debug log (`NetworkLogging`), as Android's `LoggingInterceptor` writes every
/// URL. What it has:
/// - nothing that logs a request, in any build, and no URL protocol of its own: a configuration it
///   is given loses its protocol classes, headers, cookies, cache and credentials;
/// - no redirect followed, so a grant cannot lead the app to a third host;
/// - an ephemeral configuration with no cookie store, no cache and no credential store, so nothing
///   of a transfer is kept;
/// - `ClearnetGate` ahead of every request, which stops all of them while the main account's route
///   is Tor, and `cancelInFlight()` for the calls already running when it turns to Tor;
/// - the pins of the two blob hosts, checked on every TLS connection with `ServerTrustPinning`,
///   S8.1's check, and `BlobHostGuard` ahead of every request, which refuses any origin outside
///   the allowlist and, where pins are enforced, any host without a pin, before a connection is
///   opened;
/// - an explicit timeout: a request that makes no progress for `readTimeout` fails.
///
/// `URLSession` differs from OkHttp in three ways here (`docs/parity.md`): it has no connect
/// timeout of its own, so `timeoutIntervalForRequest` covers a connection that does not open as it
/// covers a read or a write that stops; it has no call timeout to turn off, and its resource
/// timeout keeps the system default of seven days, which no transfer comes near; and it may send
/// an idempotent request again on a fresh connection when a reused one turns out closed, where
/// OkHttp, built with `retryOnConnectionFailure(false)`, fails the call.
enum BlobHttpClientFactory {
  /// How long a connection may take to open, TLS included, on Android. `URLSession` has no
  /// separate connect timeout; `readTimeout` bounds the connect.
  static let connectTimeout: Duration = .seconds(15)

  /// How long a read or a write may go without a byte: 30 s, the window over which the relay
  /// itself gives up on a slow transfer (`408`).
  static let readTimeout: Duration = .seconds(30)
  static let writeTimeout: Duration = .seconds(30)

  /// The pins of the blob hosts as this build enforces them: the mediator
  /// (`CertificatePins.blobHostConfigs`).
  struct BlobPins: Sendable {
    /// The pins.
    let pinner: CertificatePinner
    /// Whether this build enforces pins at all: then `BlobHostGuard` refuses a host that has none,
    /// so an expired pin set stops transfers rather than leaving them unpinned.
    let enforced: Bool
  }

  /// The pins valid at `now` of each blob host. A build that enforces pins (`debug` false) takes
  /// every host; one that does not (`debug` true) only those whose config says `enforceInDebug`,
  /// as Android's debug build does. The app passes `debug` true only where the app's session does
  /// not pin (`NetworkConfig.shouldEnableCertificatePinning()`), which on iOS is never, so the
  /// app's client enforces the pins in every build.
  static func pins(debug: Bool, now: Date = Date(), log: NyxLog = NyxLog(.attachments))
    -> BlobPins
  {
    var pinner = CertificatePinner()
    for config in CertificatePins.blobHostConfigs where !debug || config.enforceInDebug {
      let valid = config.validPins(at: now)
      guard !valid.isEmpty, let added = try? pinner.adding(config.domain, pins: valid) else {
        log.security("No valid pin for \(config.domain): blob transfers to it are refused")
        continue
      }
      pinner = added
    }
    return BlobPins(pinner: pinner, enforced: !debug)
  }

  /// The session for `policy` with `pins`, built from `configuration`: a fresh ephemeral one in
  /// the app. Whatever protocol classes, headers, cookies, cache or credentials `configuration`
  /// carries are dropped, and the two fixed headers are set.
  ///
  /// - Parameters:
  ///   - gate: closes the session while the route is Tor; tests pass one that never does.
  ///   - timeout: `timeoutIntervalForRequest`; tests shorten it.
  ///   - trustAnchors: for tests only, the certificates a chain is trusted to, in place of the
  ///     system's roots: Android's test `sslSocketFactory`.
  ///   - log: where the trust check writes a refused chain's security line, which names the host
  ///     only.
  static func create(
    policy: BlobUrlPolicy,
    pins: BlobPins,
    gate: ClearnetGate,
    configuration: URLSessionConfiguration = .ephemeral,
    timeout: Duration = readTimeout,
    trustAnchors: [SecCertificate]? = nil,
    log: NyxLog = NyxLog(.attachments)
  ) -> BlobSession {
    let built = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
    built.protocolClasses = URLSessionConfiguration.ephemeral.protocolClasses
    // Nothing of the phone: CFNetwork's own User-Agent names the app build and the OS, and the
    // system adds the language list. The same two values as `TorHttp` sends.
    built.httpAdditionalHeaders = ["User-Agent": "nyx", "Accept-Language": "en"]
    built.httpCookieStorage = nil
    built.httpShouldSetCookies = false
    built.httpCookieAcceptPolicy = .never
    built.urlCredentialStorage = nil
    built.urlCache = nil
    built.requestCachePolicy = .reloadIgnoringLocalCacheData
    built.timeoutIntervalForRequest = seconds(timeout)
    built.waitsForConnectivity = false
    built.httpShouldUsePipelining = false
    // An onion name never reaches the system resolver (Android's `NoOnionDns`)
    OnionNameRefusal.install(in: built)
    return BlobSession(
      urlSession: URLSession(configuration: built), gate: gate,
      hostGuard: BlobHostGuard(policy: policy, pins: pins),
      trust: BlobServerTrust(
        pinning: ServerTrustPinning(pinner: pins.pinner, log: log),
        anchors: trustAnchors.map(TrustAnchors.init)))
  }

  /// `duration` in seconds.
  static func seconds(_ duration: Duration) -> TimeInterval {
    TimeInterval(duration.components.seconds)
      + TimeInterval(duration.components.attoseconds) / 1e18
  }
}

/// What `BlobHttpClient` sends its requests through: the clearnet blob session, or a whistle
/// account's Tor session. The directory's Tor transport sends through the same shape.
public protocol BlobRequestSender: Sendable {
  /// Sends `request`, its body included, and returns the response's head and its body, unread. The
  /// caller cancels the body's task once it has read what it wants of it.
  func start(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse)
}

/// The blob HTTP client's own `URLSession`, and the checks every request it sends goes through:
/// the iOS form of the `OkHttpClient` nyx-android's factory builds.
///
/// `start(_:)` runs `BlobHostGuard` first, so no request to a host it refuses is ever handed to the
/// session; then each request gets a task delegate of its own (`BlobTaskDelegate`), which checks
/// the server's trust with the pins and refuses every redirect. The session has no delegate, so
/// nothing else sees a request.
final class BlobSession: BlobRequestSender, Sendable {
  /// The session, for tests that check how it is built.
  let urlSession: URLSession

  /// The guard every request passes first.
  let hostGuard: BlobHostGuard

  private let gate: ClearnetGate
  private let trust: BlobServerTrust

  init(urlSession: URLSession, gate: ClearnetGate, hostGuard: BlobHostGuard, trust: BlobServerTrust)
  {
    self.urlSession = urlSession
    self.gate = gate
    self.hostGuard = hostGuard
    self.trust = trust
  }

  /// Cancels the calls in flight and closes the pooled connections: the route was just turned to
  /// Tor, and a transfer must not finish its range over the clearnet. They end as network failures
  /// and are tried again over Tor.
  func cancelInFlight() async {
    await urlSession.endClearnetCalls()
  }

  /// Sends `request`, its body included, and returns the response's head and its body, unread.
  /// The caller cancels the body's task (`URLSession.AsyncBytes.task`) once it has read what it
  /// wants of it.
  ///
  /// - Throws: `ClearnetRefusedError` while the route is Tor; `BlobHostRefusedError` before
  ///   anything is sent to a host the guard refuses;
  ///   `BlobTrustRejectedError` when the server's chain failed the trust check or matched no pin;
  ///   and otherwise what `URLSession` throws, a `URLError` above all.
  func start(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
    try gate.check()
    try hostGuard.check(request.url)
    let delegate = BlobTaskDelegate(trust: trust)
    do {
      let (bytes, response) = try await urlSession.bytes(for: request, delegate: delegate)
      guard let response = response as? HTTPURLResponse else {
        bytes.task.cancel()
        throw URLError(.badServerResponse)
      }
      return (bytes, response)
    } catch {
      if delegate.rejectedTrust { throw BlobTrustRejectedError() }
      throw error
    }
  }
}

/// Refuses a request before it leaves the app (`docs/protocols/attachments.md`, "Mediator control
/// frames and transport"): an origin outside the allowlist (`BlobUrlPolicy.isAllowedOrigin(_:)`),
/// and, in a build that enforces pins, a host with no pin. The port of nyx-android's
/// `BlobHostGuard`: `BlobSession` runs it before it hands a request to `URLSession`, so no byte
/// reaches a host it refuses.
struct BlobHostGuard: Sendable {
  let policy: BlobUrlPolicy
  let pins: BlobHttpClientFactory.BlobPins

  /// Throws `BlobHostRefusedError` unless a request to `url` may leave the app.
  func check(_ url: URL?) throws(BlobHostRefusedError) {
    guard let url, policy.isAllowedOrigin(url) else {
      throw BlobHostRefusedError(reason: .notAllowed)
    }
    let host = url.host(percentEncoded: false) ?? ""
    if pins.enforced && pins.pinner.findMatchingPins(host).isEmpty {
      throw BlobHostRefusedError(reason: .notPinned)
    }
  }
}

/// `BlobHostGuard` refused a request before it left the app, for `reason`. Its description names
/// the reason only, never the URL.
struct BlobHostRefusedError: Error, Equatable, CustomStringConvertible {
  /// Why. The raw value is the Kotlin name.
  enum Reason: String, Sendable {
    /// The origin is not one of the two blob origins, or not HTTPS.
    case notAllowed = "NOT_ALLOWED"

    /// The build enforces pins and the host has none.
    case notPinned = "NOT_PINNED"
  }

  let reason: Reason

  var description: String { "Blob request refused: \(reason.rawValue)" }
}

/// The server's certificate chain failed the trust check of `BlobTaskDelegate`, or matched no pin:
/// OkHttp's `SSLPeerUnverifiedException`. No byte of the request was sent.
struct BlobTrustRejectedError: Error, CustomStringConvertible {
  var description: String { "Blob server trust rejected" }
}

/// What `BlobTaskDelegate` checks a server's trust with: the pins, and, in tests only, the
/// certificates a chain is trusted to in place of the system's roots.
struct BlobServerTrust: Sendable {
  let pinning: ServerTrustPinning
  let anchors: TrustAnchors?
}

/// Certificates a test trusts in place of the system's roots. Immutable, and the Security objects
/// are safe to read from any thread.
struct TrustAnchors: @unchecked Sendable {
  let certificates: [SecCertificate]
}

/// The delegate of one blob request: its server trust and its redirects.
///
/// - A server trust challenge goes through `ServerTrustPinning.decide(host:trust:)`: a chain the
///   system does not trust, or one that matches none of a pinned host's pins, is refused, which
///   fails the request before a byte of it is sent, and `rejectedTrust` records it. Otherwise the
///   system's default handling runs, which checks the chain again with ATS.
/// - With test anchors, the chain is evaluated against them only, and a chain they make trusted is
///   used as it is, as Android's test trust manager does.
/// - Every redirect is refused: the redirect response is the request's response.
final class BlobTaskDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  private let trust: BlobServerTrust
  private let rejected = OSAllocatedUnfairLock(initialState: false)

  init(trust: BlobServerTrust) {
    self.trust = trust
  }

  /// Whether a server trust challenge of this request was refused.
  var rejectedTrust: Bool { rejected.withLock { $0 } }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) ->
      Void
  ) {
    let space = challenge.protectionSpace
    guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let serverTrust = space.serverTrust
    else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    if let anchors = trust.anchors {
      SecTrustSetAnchorCertificates(serverTrust, anchors.certificates as CFArray)
      SecTrustSetAnchorCertificatesOnly(serverTrust, true)
    }
    switch trust.pinning.decide(host: space.host, trust: serverTrust) {
    case .reject:
      rejected.withLock { $0 = true }
      completionHandler(.cancelAuthenticationChallenge, nil)
    case .defaultHandling:
      guard trust.anchors != nil else {
        completionHandler(.performDefaultHandling, nil)
        return
      }
      if SecTrustEvaluateWithError(serverTrust, nil) {
        completionHandler(.useCredential, URLCredential(trust: serverTrust))
      } else {
        rejected.withLock { $0 = true }
        completionHandler(.cancelAuthenticationChallenge, nil)
      }
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
