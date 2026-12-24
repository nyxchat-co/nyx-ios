import Foundation

/// The HTTP/1.1 a link preview request speaks, by hand, over a connection that
/// `NetworkLinkTransport` opens to a vetted address: one GET, `Connection: close`, an answer read
/// to the end of its framing. Pure bytes in and out, so every rule here is tested without a socket.
enum LinkHTTP1 {
  /// The head of an answer, status line and headers, is read to at most this many bytes.
  static let maxHeadBytes = 16 * 1_024

  /// The most any one line of a chunked body (a size, a trailer) may be.
  static let maxLineBytes = 1_024

  /// The most the trailer of a chunked body may be, in all.
  static let maxTrailerBytes = 8 * 1_024

  /// The bytes of the GET `request` writes: no header but the ones named here.
  static func requestBytes(_ request: LinkRequest) -> [UInt8] {
    let url = request.url
    let authority =
      url.port == (url.scheme == "https" ? 443 : 80) ? url.host : "\(url.host):\(url.port)"
    let lines =
      [
        "GET \(url.requestTarget) HTTP/1.1",
        "Host: \(authority)",
        "User-Agent: \(LinkRequest.userAgent)",
      ] + (request.accept.map { ["Accept: \($0)"] } ?? []) + [
        "Accept-Encoding: identity",
        "Connection: close",
        "",
        "",
      ]
    return Array(lines.joined(separator: "\r\n").utf8)
  }

  /// The offset just past the blank line that ends the head in `bytes`, or nil while it is not
  /// all there.
  static func endOfHead(in bytes: [UInt8]) -> Int? {
    guard bytes.count >= 4 else { return nil }
    for index in 0...(bytes.count - 4)
    where bytes[index] == 0x0D && bytes[index + 1] == 0x0A && bytes[index + 2] == 0x0D
      && bytes[index + 3] == 0x0A
    {
      return index + 4
    }
    return nil
  }

  /// How the body of an answer is framed.
  enum Framing: Sendable, Equatable {
    /// No body: an answer to 1xx, 204 and 304.
    case none
    case length(Int)
    case chunked
    /// Everything up to the end of the connection.
    case untilClose
  }

  /// The head in `bytes` (up to the blank line) and how its body is framed.
  ///
  /// Refused: a status line that is not `HTTP/1.0` or `HTTP/1.1` and a three digit status; a
  /// header line without a colon or with a space before it; a `Content-Length` that is not plain
  /// digits or that is repeated with another value; a `Transfer-Encoding` other than `chunked`; a
  /// `Content-Encoding` other than `identity` (none is asked for, so a coded body is not read).
  static func parseHead(_ bytes: ArraySlice<UInt8>) throws -> (LinkResponseHead, Framing) {
    let text = String(decoding: bytes, as: UTF8.self)
    var lines = text.components(separatedBy: "\r\n")
    while lines.last == "" { lines.removeLast() }
    guard let statusLine = lines.first else { throw LinkFetchError.malformedResponse }
    let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
    guard parts.count >= 2, parts[0] == "HTTP/1.1" || parts[0] == "HTTP/1.0",
      parts[1].utf8.count == 3, parts[1].utf8.allSatisfy({ (0x30...0x39).contains($0) }),
      let status = Int(parts[1])
    else { throw LinkFetchError.malformedResponse }

    var headers: [LinkResponseHead.Header] = []
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else {
        throw LinkFetchError.malformedResponse
      }
      let name = String(line[..<colon])
      guard !name.utf8.contains(where: { $0 <= 0x20 || $0 >= 0x7F }) else {
        throw LinkFetchError.malformedResponse
      }
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers.append(.init(name: name, value: value))
    }
    let head = LinkResponseHead(status: status, headers: headers)

    if let encoding = head.header("Content-Encoding"),
      encoding.lowercased() != "identity", !encoding.isEmpty
    {
      throw LinkFetchError.unsupportedEncoding
    }
    let lengths = headers.filter { LinkResponseHead.sameName($0.name, "Content-Length") }
    if Set(lengths.map(\.value)).count > 1 { throw LinkFetchError.malformedResponse }
    if !lengths.isEmpty, head.contentLength == nil { throw LinkFetchError.malformedResponse }

    if (100...199).contains(status) || status == 204 || status == 304 { return (head, .none) }
    if let transfer = head.header("Transfer-Encoding") {
      guard transfer.lowercased() == "chunked" else { throw LinkFetchError.malformedResponse }
      return (head, .chunked)
    }
    if let length = head.contentLength { return (head, .length(length)) }
    return (head, .untilClose)
  }
}

/// Where the bytes of an answer come from: a connection, or a script in a test.
protocol LinkByteSource: Sendable {
  /// The next bytes, at most `count`, or nil when the connection has ended.
  func receive(upTo count: Int) async throws -> [UInt8]?

  func close() async
}

/// The body of an answer read from `source` as `framing` says, after the `buffered` bytes that
/// came with the head. Chunks are put back together; the end of a body that is not at the end of
/// its framing is `LinkFetchError.truncated`.
actor FramedLinkBody: LinkBody {
  private enum ChunkState {
    case size
    case data(remaining: Int)
    case dataEnd
    case trailer(read: Int)
    case done
  }

  private let source: any LinkByteSource
  private let framing: LinkHTTP1.Framing
  private var buffer: [UInt8]
  private var remaining: Int
  private var chunk = ChunkState.size
  private var ended = false

  init(source: any LinkByteSource, framing: LinkHTTP1.Framing, buffered: [UInt8]) {
    self.source = source
    self.framing = framing
    buffer = buffered
    if case .length(let length) = framing { remaining = length } else { remaining = 0 }
    if framing == .none { ended = true }
  }

  func read(upTo count: Int) async throws -> [UInt8] {
    guard count > 0, !ended else { return [] }
    switch framing {
    case .none:
      return []
    case .length:
      return try await readLength(count)
    case .untilClose:
      return try await readUntilClose(count)
    case .chunked:
      return try await readChunked(count)
    }
  }

  func close() async {
    ended = true
    buffer = []
    await source.close()
  }

  // MARK: Framings

  private func readLength(_ count: Int) async throws -> [UInt8] {
    guard remaining > 0 else {
      ended = true
      return []
    }
    if buffer.isEmpty { buffer = try await more() }
    let taken = Array(buffer.prefix(min(count, remaining)))
    buffer.removeFirst(taken.count)
    remaining -= taken.count
    if remaining == 0 { ended = true }
    return taken
  }

  private func readUntilClose(_ count: Int) async throws -> [UInt8] {
    if buffer.isEmpty {
      guard let received = try await source.receive(upTo: Self.receiveSize), !received.isEmpty
      else {
        ended = true
        return []
      }
      buffer = received
    }
    let taken = Array(buffer.prefix(count))
    buffer.removeFirst(taken.count)
    return taken
  }

  private func readChunked(_ count: Int) async throws -> [UInt8] {
    while true {
      switch chunk {
      case .size:
        let line = try await line(maxBytes: LinkHTTP1.maxLineBytes)
        let digits = line.prefix { $0 != UInt8(ascii: ";") }
        guard !digits.isEmpty, digits.count <= 15, digits.allSatisfy(Self.isHex),
          let size = Int(String(decoding: digits, as: UTF8.self), radix: 16)
        else { throw LinkFetchError.malformedResponse }
        chunk = size == 0 ? .trailer(read: 0) : .data(remaining: size)
      case .data(let left):
        if buffer.isEmpty { buffer = try await more() }
        let taken = Array(buffer.prefix(min(count, left)))
        buffer.removeFirst(taken.count)
        chunk = taken.count == left ? .dataEnd : .data(remaining: left - taken.count)
        return taken
      case .dataEnd:
        let end = try await line(maxBytes: 0)
        guard end.isEmpty else { throw LinkFetchError.malformedResponse }
        chunk = .size
      case .trailer(let read):
        let trailer = try await line(maxBytes: LinkHTTP1.maxLineBytes)
        if trailer.isEmpty {
          chunk = .done
        } else {
          guard read + trailer.count <= LinkHTTP1.maxTrailerBytes else {
            throw LinkFetchError.headTooLarge
          }
          chunk = .trailer(read: read + trailer.count)
        }
      case .done:
        ended = true
        return []
      }
    }
  }

  // MARK: Bytes

  private static let receiveSize = 16 * 1_024

  private static func isHex(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
  }

  /// More bytes from the source; the end of the connection before the framing ends is
  /// `truncated`.
  private func more() async throws -> [UInt8] {
    guard let received = try await source.receive(upTo: Self.receiveSize), !received.isEmpty else {
      throw LinkFetchError.truncated
    }
    return received
  }

  /// The next line up to its CRLF, without it; more than `maxBytes` before the CRLF is refused.
  private func line(maxBytes: Int) async throws -> [UInt8] {
    while true {
      if let end = buffer.indices.dropLast().first(where: {
        buffer[$0] == 0x0D && buffer[$0 + 1] == 0x0A
      }) {
        guard end <= maxBytes else { throw LinkFetchError.malformedResponse }
        let line = Array(buffer[..<end])
        buffer.removeFirst(end + 2)
        return line
      }
      guard buffer.count <= maxBytes + 1 else { throw LinkFetchError.malformedResponse }
      buffer.append(contentsOf: try await more())
    }
  }
}
