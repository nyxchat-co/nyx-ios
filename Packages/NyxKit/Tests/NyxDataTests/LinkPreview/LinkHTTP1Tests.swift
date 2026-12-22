import Foundation
import Testing

@testable import NyxData

/// The HTTP/1.1 of the link preview transport, as bytes in and bytes out: the request it writes,
/// the head it reads and the three framings of a body.
@Suite(.timeLimit(.minutes(1)))
struct LinkHTTP1Tests {
  private func request(_ text: String, accept: String = "text/html") throws -> [UInt8] {
    LinkHTTP1.requestBytes(LinkRequest(url: try #require(LinkURL(text)), accept: accept))
  }

  private func head(_ text: String) throws -> (LinkResponseHead, LinkHTTP1.Framing) {
    try LinkHTTP1.parseHead(Array(text.utf8)[...])
  }

  @Test("the request carries a Host, a generic agent, what it accepts and nothing else")
  func theRequestCarriesNothingElse() throws {
    let text = String(decoding: try request("https://example.org/a?b=c"), as: UTF8.self)

    #expect(
      text
        == "GET /a?b=c HTTP/1.1\r\nHost: example.org\r\nUser-Agent: Mozilla/5.0 (iPhone; Mobile)\r\nAccept: text/html\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n"
    )
    for name in ["Cookie", "Referer", "Authorization", "Origin"] {
      #expect(!text.contains(name))
    }
  }

  @Test("a port other than the default is part of the Host")
  func aNonDefaultPortIsPartOfTheHost() throws {
    let text = String(decoding: try request("https://localhost:8443/"), as: UTF8.self)

    #expect(text.contains("Host: localhost:8443\r\n"))
  }

  @Test("the end of the head is the first blank line, and not before it is all there")
  func theEndOfTheHead() {
    #expect(LinkHTTP1.endOfHead(in: Array("HTTP/1.1 200 OK\r\nA: b\r\n".utf8)) == nil)
    #expect(LinkHTTP1.endOfHead(in: Array("HTTP/1.1 200 OK\r\n\r\nbody".utf8)) == 19)
    #expect(LinkHTTP1.endOfHead(in: []) == nil)
  }

  @Test("reads the status, the headers in order and a length")
  func readsTheStatusAndHeaders() throws {
    let (head, framing) = try head(
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\ncontent-length: 12\r\nX-A:  padded \r\n"
    )

    #expect(head.status == 200)
    #expect(head.header("CONTENT-TYPE") == "text/html; charset=utf-8")
    #expect(head.header("X-A") == "padded")
    #expect(head.headers.map(\.name) == ["Content-Type", "content-length", "X-A"])
    #expect(framing == .length(12))
    #expect(head.contentType?.charset == "utf-8")
  }

  @Test("a body with no length is read to the end of the connection, 204 and 304 have none")
  func framingWithoutALength() throws {
    #expect(try head("HTTP/1.1 200 OK\r\nA: b").1 == .untilClose)
    #expect(try head("HTTP/1.1 204 No Content\r\nContent-Length: 5").1 == .none)
    #expect(try head("HTTP/1.1 304 Not Modified\r\nA: b").1 == .none)
    #expect(try head("HTTP/1.1 200 OK\r\nTransfer-Encoding: Chunked").1 == .chunked)
  }

  @Test("refuses what this client does not read")
  func refusesWhatItDoesNotRead() {
    let malformed = [
      "ICY 200 OK\r\nA: b", "HTTP/2 200\r\nA: b", "HTTP/1.1 20 OK\r\nA: b",
      "HTTP/1.1 2000 OK\r\nA: b", "HTTP/1.1 200 OK\r\nno colon here",
      "HTTP/1.1 200 OK\r\nBad Name: x", "HTTP/1.1 200 OK\r\n: empty",
      "HTTP/1.1 200 OK\r\nContent-Length: 1x",
      "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 2",
      "HTTP/1.1 200 OK\r\nContent-Length: -1", "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip",
    ]
    for text in malformed {
      #expect(throws: LinkFetchError.malformedResponse, "\(text.debugDescription)") {
        try head(text)
      }
    }
  }

  @Test("a repeated Content-Length with the same value is one length")
  func aRepeatedLengthWithTheSameValue() throws {
    #expect(try head("HTTP/1.1 200 OK\r\nContent-Length: 3\r\nContent-Length: 3").1 == .length(3))
  }

  @Test("a coded body is refused, since none is asked for")
  func aCodedBodyIsRefused() throws {
    for encoding in ["gzip", "br", "deflate"] {
      #expect(throws: LinkFetchError.unsupportedEncoding) {
        try head("HTTP/1.1 200 OK\r\nContent-Encoding: \(encoding)\r\nContent-Length: 3")
      }
    }
    #expect(
      try head("HTTP/1.1 200 OK\r\nContent-Encoding: identity\r\nContent-Length: 3").1 == .length(3)
    )
  }
}

/// `FramedLinkBody`: a length, chunks, and the end of the connection.
@Suite(.timeLimit(.minutes(1)))
struct FramedLinkBodyTests {
  private final class ScriptedSource: LinkByteSource, @unchecked Sendable {
    private let lock = NSLock()
    private var pieces: [[UInt8]]
    private(set) var closed = false

    init(_ pieces: [String]) { self.pieces = pieces.map { Array($0.utf8) } }

    func receive(upTo count: Int) async throws -> [UInt8]? {
      lock.withLock { pieces.isEmpty ? nil : pieces.removeFirst() }
    }

    func close() async { lock.withLock { closed = true } }
  }

  private func all(_ body: FramedLinkBody) async throws -> String {
    var out: [UInt8] = []
    while true {
      let piece = try await body.read(upTo: 4)
      if piece.isEmpty { return String(decoding: out, as: UTF8.self) }
      out.append(contentsOf: piece)
    }
  }

  @Test("a length takes the buffered bytes first, then the source, and stops at the length")
  func aLengthStopsAtItsEnd() async throws {
    let source = ScriptedSource(["lo wor", "ld and more"])
    let body = FramedLinkBody(source: source, framing: .length(11), buffered: Array("hel".utf8))

    #expect(try await all(body) == "hello world")
  }

  @Test("a connection that ends before the length is truncated")
  func aShortLengthIsTruncated() async {
    let body = FramedLinkBody(
      source: ScriptedSource(["abc"]), framing: .length(10), buffered: [])

    await #expect(throws: LinkFetchError.truncated) { try await all(body) }
  }

  @Test("chunks are put back together, with their extensions and trailers dropped")
  func chunksAreReassembled() async throws {
    let source = ScriptedSource(["5;ext=1\r\nhel", "lo\r\n6\r\n wor", "ld\r\n0\r\nX-T: 1\r\n\r\n"])
    let body = FramedLinkBody(source: source, framing: .chunked, buffered: [])

    #expect(try await all(body) == "hello world")
  }

  @Test("a chunk size that is not hex, or a chunk without its CRLF, is malformed")
  func aBadChunkIsMalformed() async {
    for script in [["zz\r\nabc\r\n0\r\n\r\n"], ["3\r\nabcXX0\r\n\r\n"], ["\r\n"]] {
      let body = FramedLinkBody(source: ScriptedSource(script), framing: .chunked, buffered: [])
      await #expect(throws: LinkFetchError.malformedResponse, "\(script)") { try await all(body) }
    }
  }

  @Test("a chunked body cut off before its last chunk is truncated")
  func aCutChunkedBodyIsTruncated() async {
    let body = FramedLinkBody(
      source: ScriptedSource(["5\r\nhel"]), framing: .chunked, buffered: [])

    await #expect(throws: LinkFetchError.truncated) { try await all(body) }
  }

  @Test("a trailer past its cap is refused")
  func aHugeTrailerIsRefused() async {
    let trailer = (0..<20).map { _ in "X: \(String(repeating: "a", count: 900))\r\n" }.joined()
    let body = FramedLinkBody(
      source: ScriptedSource(["0\r\n" + trailer + "\r\n"]), framing: .chunked, buffered: [])

    await #expect(throws: LinkFetchError.headTooLarge) { try await all(body) }
  }

  @Test("without a length the body ends with the connection")
  func untilClose() async throws {
    let body = FramedLinkBody(
      source: ScriptedSource(["abc", "def"]), framing: .untilClose, buffered: Array("x".utf8))

    #expect(try await all(body) == "xabcdef")
  }

  @Test("closing the body closes the source and ends the reading")
  func closingEndsTheReading() async throws {
    let source = ScriptedSource(["abcdef"])
    let body = FramedLinkBody(source: source, framing: .length(6), buffered: [])

    await body.close()

    #expect(source.closed)
    #expect(try await body.read(upTo: 10).isEmpty)
  }
}

/// `MediaType`, the `Content-Type` of a page or a picture.
@Suite(.timeLimit(.minutes(1)))
struct MediaTypeTests {
  @Test("reads the type in lower case and the first charset, quoted or not")
  func readsTypeAndCharset() {
    #expect(MediaType("Text/HTML; Charset=UTF-8")?.charset == "UTF-8")
    #expect(MediaType("Text/HTML")?.type == "text")
    #expect(MediaType("text/html; charset=\"windows-1251\"")?.charset == "windows-1251")
    #expect(MediaType("text/html; q=1; charset=iso-8859-2")?.charset == "iso-8859-2")
    #expect(MediaType("image/png")?.charset == nil)
  }

  @Test("a header that is not type/subtype is no media type")
  func notAMediaType() {
    for header in ["", "text", "text/", "/html", "; charset=utf-8", "te xt/html"] {
      #expect(MediaType(header) == nil, "\(header.debugDescription)")
    }
  }
}
