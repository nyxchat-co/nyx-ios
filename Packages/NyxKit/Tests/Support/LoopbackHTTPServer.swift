import Foundation
import Network
import Security
import os

/// An HTTPS server on the loopback interface, for the tests of the HTTP clients (the blob client,
/// the organisation directory): the part of OkHttp's `MockWebServer` that nyx-android's
/// `BlobHttpClientTest` and `OrgDirectoryDataSourceTest` use. An `NWListener` on
/// 127.0.0.1, on a port the system picks, with TLS from a `TestTls` identity, that speaks HTTP/1.1
/// itself over it. No ALPN is offered, so a client speaks HTTP/1.1, as Android's test server is
/// set to. Without a `TestTls` it speaks plain HTTP, for the tests of the app's pinned session,
/// which trusts no test anchor.
///
/// It records every request a client sends (`requestCount`, `takeRequest`), and answers them in
/// order with the responses queued (`enqueue`); a request with none queued gets a `500`. A
/// response can withhold its head, or stop after some of its body, until the server stops, which
/// is how a test makes a response that does not start or a body that stalls without waiting on a
/// clock; and it can send its body in chunks.
public final class LoopbackHTTPServer: Sendable {
  /// What the server answers one request with.
  public struct Response: Sendable {
    public var code: Int
    public var headers: [(name: String, value: String)] = []
    public var body: [UInt8] = []
    /// Sends the body with `Transfer-Encoding: chunked`, in chunks of this many bytes.
    public var chunkBytes: Int?
    /// Sends nothing at all, until the server stops: MockWebServer's `headersDelay`.
    public var withholdsHead = false
    /// Sends this many bytes of the body and then nothing more, until the server stops:
    /// MockWebServer's `throttleBody`.
    public var stallsAfter: Int?

    public init(_ code: Int, headers: [(name: String, value: String)] = [], body: [UInt8] = []) {
      self.code = code
      self.headers = headers
      self.body = body
    }
  }

  /// One request a client sent.
  public struct Request: Sendable {
    public let method: String
    /// The request target as sent: the path and the query.
    public let target: String
    /// The header lines exactly as they arrived, in order: nothing is added, defaulted or merged,
    /// so a header the client left out (`Content-Length` included) is absent here.
    public let headers: [(name: String, value: String)]
    public let body: [UInt8]

    /// The path, as sent.
    public var path: String { String(target.prefix { $0 != "?" }) }

    /// The query, as sent, or nil without a `?`.
    public var query: String? {
      guard let mark = target.firstIndex(of: "?") else { return nil }
      return String(target[target.index(after: mark)...])
    }

    /// The value of the first header named `name`, in any case.
    public func header(_ name: String) -> String? {
      headers.first { $0.name.lowercased() == name.lowercased() }?.value
    }

    /// The value of the query parameter `name`, as sent.
    public func queryParameter(_ name: String) -> String? {
      query?.split(separator: "&", omittingEmptySubsequences: false)
        .first { $0.prefix { $0 != "=" } == name }
        .map { String($0.drop { $0 != "=" }.dropFirst()) }
    }
  }

  private struct State {
    var responses: [Response] = []
    var requests: [Request] = []
    var taken = 0
    var connections: [NWConnection] = []
  }

  private let listener: NWListener
  private let scheme: String
  private let queue = DispatchQueue(label: "com.nyx.nyxchat.tests.loopback-http")
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let port = OSAllocatedUnfairLock(initialState: UInt16(0))

  /// A server that presents `tls`'s identity. `start()` starts it.
  public init(tls: TestTls) throws {
    let options = NWProtocolTLS.Options()
    guard let identity = sec_identity_create(tls.identity) else {
      throw TestTlsError("The test identity cannot serve TLS")
    }
    sec_protocol_options_set_local_identity(options.securityProtocolOptions, identity)
    sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
    let parameters = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    scheme = "https"
  }

  /// A server that speaks plain HTTP. `start()` starts it.
  public init() throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    scheme = "http"
  }

  /// `https://127.0.0.1:<port>` (`http` without TLS), once started.
  public var origin: String { "\(scheme)://127.0.0.1:\(port.withLock { $0 })" }

  /// The port, once started.
  public var portNumber: UInt16 { port.withLock { $0 } }

  /// The host clients reach it by.
  public var hostName: String { "127.0.0.1" }

  /// How many requests reached it.
  public var requestCount: Int { state.withLock { $0.requests.count } }

  /// How many connections it accepted.
  public var connectionCount: Int { state.withLock { $0.connections.count } }

  /// Starts listening.
  public func start() async throws {
    let started = OSAllocatedUnfairLock(initialState: false)
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { [listener] state in
        let result: Result<UInt16, any Error>? =
          switch state {
          case .ready: listener.port.map { .success($0.rawValue) }
          case .failed(let error): .failure(error)
          default: nil
          }
        guard let result else { return }
        let first = started.withLock { started in
          defer { started = true }
          return !started
        }
        if first { continuation.resume(with: result) }
      }
      listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
      listener.start(queue: queue)
    }
    self.port.withLock { $0 = port }
  }

  /// Stops listening and drops every connection, a withheld or stalled response included.
  public func stop() {
    listener.cancel()
    for connection in state.withLock({ $0.connections }) { connection.cancel() }
  }

  /// Queues `response` for the next request that has none.
  public func enqueue(_ response: Response) {
    state.withLock { $0.responses.append(response) }
  }

  /// The oldest request not taken yet, waiting up to `timeout` for it to arrive.
  public func takeRequest(timeout: Duration = .seconds(5)) async throws -> Request {
    let arrived = await waitUntil(timeout: timeout) {
      state.withLock { $0.taken < $0.requests.count }
    }
    guard arrived else { throw TestTlsError("No request reached the server") }
    return state.withLock { state in
      defer { state.taken += 1 }
      return state.requests[state.taken]
    }
  }

  private func accept(_ connection: NWConnection) {
    state.withLock { $0.connections.append(connection) }
    connection.start(queue: queue)
    receive(connection, buffer: [])
  }

  /// Reads `connection` until a whole request is buffered, answers it, and reads the next one.
  private func receive(_ connection: NWConnection, buffer: [UInt8]) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
      [weak self] content, _, isComplete, error in
      guard let self else { return }
      var buffer = buffer
      if let content { buffer += content }
      while let (request, rest) = Self.takeRequest(from: buffer) {
        buffer = rest
        let response = self.state.withLock { state in
          state.requests.append(request)
          return state.responses.isEmpty ? Response(500) : state.responses.removeFirst()
        }
        // A withheld or stalled response holds the connection until the server stops
        guard self.send(response, on: connection) else { return }
      }
      guard error == nil, !isComplete else { return }
      self.receive(connection, buffer: buffer)
    }
  }

  /// Sends `response`; false when it stops part way, which leaves the connection to `stop()`.
  private func send(_ response: Response, on connection: NWConnection) -> Bool {
    if response.withholdsHead { return false }
    var head = "HTTP/1.1 \(response.code) \(Self.reason(response.code))\r\n"
    for header in response.headers { head += "\(header.name): \(header.value)\r\n" }
    var body = response.body
    if let stallsAfter = response.stallsAfter { body = Array(body.prefix(stallsAfter)) }
    if let chunkBytes = response.chunkBytes {
      head += "Transfer-Encoding: chunked\r\n\r\n"
      var framed: [UInt8] = []
      for start in stride(from: 0, to: body.count, by: chunkBytes) {
        let chunk = body[start..<min(start + chunkBytes, body.count)]
        framed += Array(String(chunk.count, radix: 16).utf8) + [0x0D, 0x0A] + chunk + [0x0D, 0x0A]
      }
      if response.stallsAfter == nil { framed += Array("0\r\n\r\n".utf8) }
      body = framed
    } else {
      head += "Content-Length: \(response.body.count)\r\n\r\n"
    }
    connection.send(content: Data(Array(head.utf8) + body), completion: .idempotent)
    return response.stallsAfter == nil
  }

  /// The first whole request of `buffer` and what follows it, or nil while none is buffered.
  /// Request bodies come with `Content-Length`, as `URLSession` sends a body it is handed whole.
  /// Without one the request is framed as having no body (RFC 9112 section 6.3), but only the
  /// framing assumes that: the recorded headers stay as sent.
  private static func takeRequest(from buffer: [UInt8]) -> (Request, [UInt8])? {
    let separator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
    guard
      let end = (0..<max(buffer.count - 3, 0)).first(where: { index in
        buffer[index..<(index + 4)].elementsEqual(separator)
      })
    else { return nil }
    let lines = String(decoding: buffer[..<end], as: UTF8.self).components(separatedBy: "\r\n")
    let requestLine = lines.first?.split(separator: " ") ?? []
    guard requestLine.count == 3 else { return nil }
    let headers = lines.dropFirst().compactMap { line -> (name: String, value: String)? in
      guard let colon = line.firstIndex(of: ":") else { return nil }
      return (
        String(line[..<colon]),
        String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
      )
    }
    let contentLength = headers.first { $0.name.lowercased() == "content-length" }
    let length = contentLength.flatMap { Int($0.value) } ?? 0
    let bodyStart = end + 4
    guard buffer.count >= bodyStart + length else { return nil }
    let request = Request(
      method: String(requestLine[0]), target: String(requestLine[1]), headers: headers,
      body: Array(buffer[bodyStart..<(bodyStart + length)]))
    return (request, Array(buffer[(bodyStart + length)...]))
  }

  private static func reason(_ code: Int) -> String {
    switch code {
    case 200: "OK"
    case 201: "Created"
    case 206: "Partial Content"
    case 301: "Moved Permanently"
    case 302: "Found"
    case 307: "Temporary Redirect"
    case 308: "Resume Incomplete"
    default: "Status"
    }
  }
}
