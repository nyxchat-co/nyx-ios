import Foundation
import Network
import Security
import os

/// The link preview transport over `Network.framework`: a TCP connection straight to an address
/// the caller vetted, TLS on top of it, and the HTTP/1.1 of `LinkHTTP1` by hand.
///
/// Why not `URLSession`: a `URLSession` request resolves its host itself, so the address the
/// resolver vetted would not be the one the connection goes to, and a request to an IP literal
/// breaks the name the server's certificate is checked against. Here the address is chosen by the
/// caller and the certificate is checked against the host name, which is also what the TLS
/// handshake names to the server (SNI).
///
/// - **Trust.** The system's anchors, evaluated for the SSL policy of the host name. Tests pass
///   `trustedAnchors`, which replace them.
/// - **Nothing persists.** No cookie, cache, credential or referer exists in this stack; the
///   connection is made for one request, closes with the answer, and never uses a proxy.
/// - **Limits.** The connection waits `connectTimeout` to be made and `readTimeout` for each read
///   of the answer (`clock` measures both), and the head is at most `LinkHTTP1.maxHeadBytes`.
struct NetworkLinkTransport: LinkTransport {
  static let connectTimeout = Duration.seconds(5)
  static let readTimeout = Duration.seconds(5)

  private let trustedAnchors: [SecCertificate]?
  private let clock: any Clock<Duration>
  private let queue = DispatchQueue(label: "com.nyx.nyxchat.link-preview-transport")
  private let live = OpenSources()

  /// - Parameter trustedAnchors: the only certificates a chain may end in; nil for the system's.
  init(trustedAnchors: [SecCertificate]?, clock: any Clock<Duration>) {
    self.trustedAnchors = trustedAnchors
    self.clock = clock
  }

  func cancelInFlight() {
    live.cancelAll()
  }

  func get(_ request: LinkRequest, via addresses: [IPAddress]) async throws -> LinkResponse {
    var failure: any Error = LinkFetchError.connectFailed
    for address in addresses {
      try Task.checkCancellation()
      do {
        return try await open(request, to: address)
      } catch is CancellationError {
        throw CancellationError()
      } catch LinkFetchError.untrusted {
        throw LinkFetchError.untrusted
      } catch {
        failure = error
      }
    }
    throw failure
  }

  private func open(_ request: LinkRequest, to address: IPAddress) async throws -> LinkResponse {
    guard let host = Self.host(of: address),
      let port = NWEndpoint.Port(rawValue: UInt16(request.url.port))
    else { throw LinkFetchError.connectFailed }
    let verdict = TrustVerdict()
    let connection = NWConnection(
      to: .hostPort(host: host, port: port),
      using: parameters(hostName: request.url.host, verdict: verdict))
    let source = NetworkByteSource(
      connection: connection, clock: clock, queue: queue, registry: live)
    do {
      try await withLinkTimeout(Self.connectTimeout, clock: clock) {
        try await source.connect(verdict: verdict)
      }
      try await source.send(LinkHTTP1.requestBytes(request))

      var received: [UInt8] = []
      var headEnd: Int?
      while headEnd == nil {
        guard let piece = try await source.receive(upTo: 4 * 1_024), !piece.isEmpty else {
          throw LinkFetchError.truncated
        }
        received.append(contentsOf: piece)
        headEnd = LinkHTTP1.endOfHead(in: received)
        if headEnd == nil, received.count > LinkHTTP1.maxHeadBytes {
          throw LinkFetchError.headTooLarge
        }
      }
      let end = headEnd ?? received.count
      guard end <= LinkHTTP1.maxHeadBytes else { throw LinkFetchError.headTooLarge }
      let (head, framing) = try LinkHTTP1.parseHead(received[..<(end - 4)])
      let body = FramedLinkBody(
        source: source, framing: framing, buffered: Array(received[end...]))
      return LinkResponse(head: head, body: body)
    } catch {
      await source.close()
      throw error
    }
  }

  private static func host(of address: IPAddress) -> NWEndpoint.Host? {
    switch address.bytes.count {
    case 4: IPv4Address(Data(address.bytes)).map { .ipv4($0) }
    case 16: IPv6Address(Data(address.bytes)).map { .ipv6($0) }
    default: nil
    }
  }

  private func parameters(hostName: String, verdict: TrustVerdict) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_tls_server_name(options, hostName)
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
    let anchors = trustedAnchors
    sec_protocol_options_set_verify_block(
      options,
      { _, trust, complete in
        let reference = sec_trust_copy_ref(trust).takeRetainedValue()
        SecTrustSetPolicies(reference, SecPolicyCreateSSL(true, hostName as CFString))
        if let anchors {
          SecTrustSetAnchorCertificates(reference, anchors as CFArray)
          SecTrustSetAnchorCertificatesOnly(reference, true)
        }
        let trusted = SecTrustEvaluateWithError(reference, nil)
        if !trusted { verdict.reject() }
        complete(trusted)
      }, queue)

    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = false
    let parameters = NWParameters(tls: tls, tcp: tcp)
    parameters.preferNoProxies = true
    return parameters
  }
}

/// Whether the certificate check of a connection refused the server.
private final class TrustVerdict: Sendable {
  private let rejected = OSAllocatedUnfairLock(initialState: false)

  func reject() { rejected.withLock { $0 = true } }

  var wasRejected: Bool { rejected.withLock { $0 } }
}

/// The connections of a transport that are open, until their source is closed.
private final class OpenSources: Sendable {
  private let sources = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: NetworkByteSource]())

  func add(_ source: NetworkByteSource) {
    sources.withLock { $0[ObjectIdentifier(source)] = source }
  }

  func remove(_ source: NetworkByteSource) {
    sources.withLock { _ = $0.removeValue(forKey: ObjectIdentifier(source)) }
  }

  func cancelAll() {
    for source in sources.withLock({ Array($0.values) }) { source.cancel() }
  }
}

/// One `NWConnection` as the bytes of an answer.
private final class NetworkByteSource: LinkByteSource, @unchecked Sendable {
  private let connection: NWConnection
  private let clock: any Clock<Duration>
  private let queue: DispatchQueue
  private let registry: OpenSources

  init(
    connection: NWConnection, clock: any Clock<Duration>, queue: DispatchQueue,
    registry: OpenSources
  ) {
    self.connection = connection
    self.clock = clock
    self.queue = queue
    self.registry = registry
    registry.add(self)
  }

  func cancel() {
    connection.cancel()
  }

  /// Opens the connection and returns once the TLS handshake is done.
  func connect(verdict: TrustVerdict) async throws {
    let connection = connection
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let once = OSAllocatedUnfairLock(initialState: false)
        let finish: @Sendable (Result<Void, any Error>) -> Void = { result in
          let first = once.withLock { done -> Bool in
            defer { done = true }
            return !done
          }
          if first { continuation.resume(with: result) }
        }
        connection.stateUpdateHandler = { state in
          switch state {
          case .ready:
            finish(.success(()))
          case .failed, .waiting:
            // `waiting` is a path that is not there now: no point in waiting for it
            finish(
              .failure(
                verdict.wasRejected ? LinkFetchError.untrusted : LinkFetchError.connectFailed))
            connection.cancel()
          case .cancelled:
            finish(.failure(verdict.wasRejected ? LinkFetchError.untrusted : CancellationError()))
          default:
            break
          }
        }
        connection.start(queue: queue)
      }
    } onCancel: {
      connection.cancel()
    }
  }

  func send(_ bytes: [UInt8]) async throws {
    let connection = connection
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        connection.send(
          content: Data(bytes),
          completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
          })
      }
    } onCancel: {
      connection.cancel()
    }
  }

  func receive(upTo count: Int) async throws -> [UInt8]? {
    let connection = connection
    return try await withLinkTimeout(NetworkLinkTransport.readTimeout, clock: clock) {
      // An empty message that is not the end carries nothing: read again
      while true {
        let piece: [UInt8]? = try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<[UInt8]?, any Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: count) {
              data, _, isComplete, error in
              if let data, !data.isEmpty {
                continuation.resume(returning: [UInt8](data))
              } else if let error {
                continuation.resume(throwing: error)
              } else if isComplete {
                continuation.resume(returning: nil)
              } else {
                continuation.resume(returning: [])
              }
            }
          }
        } onCancel: {
          connection.cancel()
        }
        if piece?.isEmpty != true { return piece }
      }
    }
  }

  func close() async {
    registry.remove(self)
    connection.cancel()
  }
}
