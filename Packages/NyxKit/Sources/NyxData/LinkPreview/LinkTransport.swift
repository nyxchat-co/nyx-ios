import Foundation
import NyxNetwork

/// A GET of one page or picture for the link preview client: the URL and what the client accepts.
/// No cookie, no `Referer`, no credential and no other header is ever added to it.
struct LinkRequest: Sendable, Hashable {
  /// What this client calls itself, for the page and the picture: the name of a messenger's
  /// preview client. X, YouTube, TikTok and Reddit give their `og:` tags only to known preview
  /// clients (Reddit answers a page request that has `Accept: text/html` with a 404, so a page
  /// is asked for with no `Accept`). Signal sends the same `User-Agent`; the rest of the request
  /// (`Accept-Encoding: identity`, `Connection: close`) is this client's own.
  static let userAgent = "WhatsApp/2"

  let url: LinkURL
  /// What the client accepts; nil sends no `Accept` header, as for a page.
  let accept: String?
}

/// The status line and the headers of an answer.
struct LinkResponseHead: Sendable {
  let status: Int
  /// The headers as received, in order.
  let headers: [Header]

  struct Header: Sendable, Hashable {
    let name: String
    let value: String
  }

  init(status: Int, headers: [Header]) {
    self.status = status
    self.headers = headers
  }

  /// The value of the first header named `name`, compared without case, or nil.
  func header(_ name: String) -> String? {
    headers.first { LinkResponseHead.sameName($0.name, name) }?.value
  }

  /// The `Content-Length`, when the header is there once, as plain digits.
  var contentLength: Int? {
    guard let value = header("Content-Length"), !value.isEmpty, value.utf8.count <= 18,
      value.utf8.allSatisfy({ (0x30...0x39).contains($0) })
    else { return nil }
    return Int(value)
  }

  /// The media type the `Content-Type` header names, or nil when there is none or it is not one.
  var contentType: MediaType? { header("Content-Type").flatMap(MediaType.init) }

  /// Header names are ASCII; they match without regard to the case of an ASCII letter.
  static func sameName(_ a: String, _ b: String) -> Bool {
    let left = Array(a.utf8)
    let right = Array(b.utf8)
    guard left.count == right.count else { return false }
    return zip(left, right).allSatisfy { lowered($0) == lowered($1) }
  }

  private static func lowered(_ byte: UInt8) -> UInt8 {
    (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
  }
}

/// What a `Content-Type` header says: `type/subtype` in lower case and the first `charset`.
struct MediaType: Sendable, Hashable {
  let type: String
  let subtype: String
  /// The `charset` parameter as written, quotes removed, or nil.
  let charset: String?

  /// The media type `header` names, or nil when it does not start with `type/subtype`.
  init?(_ header: String) {
    let bytes = Array(header.utf8)
    var index = 0
    func token() -> String? {
      let start = index
      while index < bytes.count, MediaType.isTokenByte(bytes[index]) { index += 1 }
      return index > start ? String(decoding: bytes[start..<index], as: UTF8.self) : nil
    }
    while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09 { index += 1 }
    guard let type = token(), index < bytes.count, bytes[index] == UInt8(ascii: "/") else {
      return nil
    }
    index += 1
    guard let subtype = token() else { return nil }
    self.type = type.lowercased()
    self.subtype = subtype.lowercased()

    var charset: String?
    while index < bytes.count, charset == nil {
      guard bytes[index] == UInt8(ascii: ";") else {
        index += 1
        continue
      }
      index += 1
      while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09 { index += 1 }
      guard let name = token(), index < bytes.count, bytes[index] == UInt8(ascii: "=") else {
        continue
      }
      index += 1
      var value: String?
      if index < bytes.count, bytes[index] == UInt8(ascii: "\"") {
        index += 1
        let start = index
        while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += 1 }
        value = String(decoding: bytes[start..<index], as: UTF8.self)
        if index < bytes.count { index += 1 }
      } else {
        value = token()
      }
      if name.lowercased() == "charset" { charset = value }
    }
    self.charset = charset
  }

  private static func isTokenByte(_ byte: UInt8) -> Bool {
    switch byte {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
    default: Array("-!#$%&'*+.^_`|~{}".utf8).contains(byte)
    }
  }
}

/// The body of an answer, read in pieces. Reading is one reader at a time.
protocol LinkBody: Sendable {
  /// The next bytes of the body, at most `count` of them, or none at its end.
  ///
  /// - Throws: `LinkFetchError.truncated` when the connection ends before the body does, and
  ///   what the connection throws.
  func read(upTo count: Int) async throws -> [UInt8]

  /// Ends the exchange; what is left of the body is never read.
  func close() async
}

/// A head and the body behind it.
struct LinkResponse: Sendable {
  let head: LinkResponseHead
  let body: any LinkBody
}

/// Sends a GET to an address the caller has vetted, and reads the head of the answer.
///
/// It resolves nothing: it connects to one of `addresses` and to no other, so a name that is
/// looked up again after it was checked cannot lead anywhere else. The connection is made for this
/// request alone and keeps no cookie, cache or credential.
protocol LinkTransport: Sendable {
  /// The answer to `request`, tried at each of `addresses` in turn until one connects.
  ///
  /// - Throws: `LinkFetchError`, `CancellationError`, or what the connection throws.
  func get(_ request: LinkRequest, via addresses: [IPAddress]) async throws -> LinkResponse

  /// Ends every connection that is open, as the route turns to Tor.
  func cancelInFlight()
}

extension LinkTransport {
  func cancelInFlight() {}
}

/// A transport that asks `gate` before each request: a fetch under way when "Use Tor for all chats"
/// is turned on ends at its next request, whether the next page of a redirect or the picture.
struct GatedLinkTransport: LinkTransport {
  let gate: ClearnetGate
  let transport: any LinkTransport

  func get(_ request: LinkRequest, via addresses: [IPAddress]) async throws -> LinkResponse {
    try gate.check()
    return try await transport.get(request, via: addresses)
  }

  func cancelInFlight() {
    transport.cancelInFlight()
  }
}

/// A resolver that asks `gate` before each lookup: no name of a hop goes to the system's resolver
/// once the route is Tor.
struct GatedHostResolver: HostResolver {
  let gate: ClearnetGate
  let resolver: any HostResolver

  func resolve(_ host: String) async throws -> [IPAddress] {
    try gate.check()
    return try await resolver.resolve(host)
  }
}

/// Runs `operation` and gives up with `LinkFetchError.timedOut` once `duration` has passed on
/// `clock`; the operation is then cancelled.
func withLinkTimeout<Value: Sendable>(
  _ duration: Duration, clock: any Clock<Duration>,
  _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
  try await withThrowingTaskGroup(of: Value.self) { group in
    group.addTask { try await operation() }
    group.addTask {
      try await clock.sleep(for: duration)
      throw LinkFetchError.timedOut
    }
    defer { group.cancelAll() }
    guard let first = try await group.next() else { throw CancellationError() }
    return first
  }
}

extension LinkBody {
  /// At most `limit` bytes of the body. With `failOnMore`, one byte past the limit makes the
  /// result nil; without it the rest is simply left unread. Nyx-android's `readAtMost`.
  func readAtMost(_ limit: Int, failOnMore: Bool) async throws -> [UInt8]? {
    var out: [UInt8] = []
    out.reserveCapacity(min(limit, 32 * 1_024))
    while out.count < limit {
      try Task.checkCancellation()
      let piece = try await read(upTo: min(8 * 1_024, limit - out.count))
      if piece.isEmpty { return out }
      out.append(contentsOf: piece)
    }
    if failOnMore, !(try await read(upTo: 1)).isEmpty { return nil }
    return out
  }
}
