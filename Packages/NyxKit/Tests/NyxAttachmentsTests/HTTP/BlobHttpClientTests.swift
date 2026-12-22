import Foundation
import NyxBlobCrypto
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `BlobHttpClient` against a local HTTPS server (`docs/protocols/attachments.md`, "Mediator
/// control frames and transport"): the shapes of the PUT, the status query and the GET; what it
/// refuses before a byte leaves (a host outside the list, a handle that breaks its pattern, a host
/// without a pin); a certificate that matches no pin; redirects, which are never followed; the size
/// cut-off; timeouts; and how its own session is built. The port of nyx-android's
/// `BlobHttpClientTest` as it stands once the relay is the one transport (nyx-android 81e0209).
///
/// The server presents a certificate made for this run (`TestTls`); the client trusts it as its
/// only anchor, and pins it unless a test says otherwise. The server's origin stands in for the
/// mediator origin. Where Android's tests read an `OkHttpClient`'s interceptors, cookie jar, cache
/// and timeouts, these read the session's configuration; and the app's client enforces its pins in
/// every build on iOS, so the debug-build cases check that it does.
@Suite(.timeLimit(.minutes(1)))
final class BlobHttpClientTests: Sendable {
  static let blob = "0m2JeFP9JgrI1NtrYYWwSg"
  static let handle = "Zq3k_9LmNoPqRsTuVwXy12"
  static let token = "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo"
  static let ctSize: Int64 = 200
  static let shortTimeout: Duration = .milliseconds(300)
  static let relayRange: Int64 = 8 * 1024 * 1024
  static let appMediator = "https://mediator.nyxchat.co"

  let tls: TestTls
  let server: LoopbackHTTPServer
  let other: LoopbackHTTPServer
  let folder = TemporaryFolder()
  let sink = RecordingLogSink()
  let bytes: [UInt8] = (0..<Int(BlobHttpClientTests.ctSize)).map {
    UInt8(truncatingIfNeeded: $0 * 7 + 3)
  }
  let file: URL

  init() throws {
    tls = try TestTls.localhost()
    server = try LoopbackHTTPServer(tls: tls)
    other = try LoopbackHTTPServer(tls: tls)
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    file = folder.url.appending(path: "object.nyxb")
    try Data(bytes).write(to: file)
  }

  deinit {
    server.stop()
    other.stop()
  }

  func start() async throws {
    try await server.start()
    try await other.start()
  }

  var origin: String { server.origin }

  var policy: BlobUrlPolicy { BlobUrlPolicy(mediatorOrigin: origin) }

  func pins(_ pins: String..., enforced: Bool = true) throws
    -> BlobHttpClientFactory.BlobPins
  {
    var pinner = CertificatePinner()
    if !pins.isEmpty { pinner = try pinner.adding(server.hostName, pins: pins) }
    return BlobHttpClientFactory.BlobPins(pinner: pinner, enforced: enforced)
  }

  private func clientWith(
    _ pins: BlobHttpClientFactory.BlobPins,
    policy: BlobUrlPolicy? = nil,
    configuration: URLSessionConfiguration = .ephemeral,
    timeout: Duration = .seconds(5),
    gate: ClearnetGate = ClearnetGate(torRoute: { false })
  ) -> BlobHttpClient {
    let policy = policy ?? self.policy
    return BlobHttpClient(
      session: BlobHttpClientFactory.create(
        policy: policy, pins: pins, gate: gate, configuration: configuration, timeout: timeout,
        trustAnchors: [tls.certificate], log: sink.log(.attachments)),
      policy: policy)
  }

  func client() throws -> BlobHttpClient { clientWith(try pins(tls.pin)) }

  let relay = BlobTarget.relay(
    handle: BlobHttpClientTests.handle, token: BlobHttpClientTests.token)

  func respond(
    _ code: Int, headers: [(name: String, value: String)] = [], body: [UInt8] = [],
    _ configure: (inout LoopbackHTTPServer.Response) -> Void = { _ in }
  ) {
    var response = LoopbackHTTPServer.Response(code, headers: headers, body: body)
    configure(&response)
    server.enqueue(response)
  }

  private func slice(_ range: Range<Int>? = nil) -> [UInt8] {
    Array(bytes[range ?? bytes.indices])
  }

  private func take() async throws -> LoopbackHTTPServer.Request {
    try await server.takeRequest()
  }

  // MARK: - Uploads

  @Test(
    "should PUT a whole object to the relay with its Content-Range, the octet-stream type and its bearer token, and no cookie"
  )
  func putWholeObject() async throws {
    try await start()
    respond(201)

    let result = try await client().put(
      target: relay, ciphertextSize: Self.ctSize, file: file, offset: 0, length: Self.ctSize)

    #expect(result == .complete)
    let request = try await take()
    #expect(request.method == "PUT")
    #expect(request.path == "/blob/v1/\(Self.handle)")
    #expect(request.query == nil)
    #expect(request.header("Content-Range") == "bytes 0-199/200")
    #expect(request.header("Content-Length") == "200")
    #expect(request.header("Content-Type") == "application/octet-stream")
    #expect(request.header("Authorization") == "Bearer \(Self.token)")
    #expect(request.header("Cookie") == nil)
    #expect(request.header("Accept-Encoding") == "identity")
    #expect(request.body == bytes)
  }

  @Test(
    "should PUT a chunk to the relay with its bearer token in a header and the octet-stream type")
  func putRelayChunk() async throws {
    try await start()
    respond(308, headers: [("Range", "bytes=0-149")])

    let result = try await client().put(
      target: relay, ciphertextSize: Self.ctSize, file: file, offset: 100, length: 50)

    #expect(result == .incomplete(persistedBytes: 150))
    let request = try await take()
    #expect(request.path == "/blob/v1/\(Self.handle)")
    #expect(request.query == nil)
    #expect(request.header("Authorization") == "Bearer \(Self.token)")
    #expect(request.header("Content-Type") == "application/octet-stream")
    #expect(request.header("Content-Range") == "bytes 100-149/200")
    #expect(request.body == slice(100..<150))
  }

  @Test(
    "should send nothing while all chats go through Tor, and fail as a network failure to try again"
  )
  func closedWhileTor() async throws {
    try await start()
    let client = clientWith(try pins(tls.pin), gate: ClearnetGate(torRoute: { true }))

    let result = try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize)

    #expect(result == .failed(.network))
    #expect(server.requestCount == 0)
  }

  @Test("should ask for the stored offset with an empty PUT")
  func queryUpload() async throws {
    try await start()
    respond(308, headers: [("Range", "bytes=0-99")])
    respond(308)
    respond(200)
    let client = try client()

    #expect(
      try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize)
        == .incomplete(persistedBytes: 100))
    #expect(
      try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize)
        == .incomplete(persistedBytes: 0))
    #expect(try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize) == .complete)

    // OkHttp's empty body always sends `Content-Length: 0`; the server records the headers as
    // they arrived, so a missing one would show here as nil
    let first = try await take()
    #expect(first.method == "PUT")
    #expect(first.header("Content-Range") == "bytes */200")
    #expect(first.header("Content-Length") == "0")
    #expect(first.header("Transfer-Encoding") == nil)
    #expect(first.body.isEmpty)
    let second = try await take()
    #expect(first.header("Authorization") == "Bearer \(Self.token)")
    #expect(second.header("Authorization") == "Bearer \(Self.token)")
    #expect(second.header("Content-Length") == "0")
    #expect(try await take().header("Content-Length") == "0")
  }

  @Test("should read a 308 whose Range it cannot use as malformed")
  func malformedStoredRange() async throws {
    try await start()
    let client = try client()

    for range in [
      "bytes=5-99", "bytes=0-200", "bytes=0-", "bytes 0-99", "items=0-99", "bytes=0-99,120-130",
    ] {
      respond(308, headers: [("Range", range)])

      #expect(
        try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize)
          == .failed(.malformed), "\(range)")
    }
  }

  @Test("should hand back an error status with its Retry-After in whole seconds")
  func errorStatus() async throws {
    try await start()
    respond(429, headers: [("Retry-After", "7")])
    respond(503, headers: [("Retry-After", "Wed, 21 Oct 2026 07:28:00 GMT")])
    respond(410)
    respond(401)
    let client = try client()

    #expect(
      try await client.put(
        target: relay, ciphertextSize: Self.ctSize, file: file, offset: 0, length: Self.ctSize)
        == .failed(.status(code: 429, retryAfterSeconds: 7)))
    #expect(
      try await client.put(
        target: relay, ciphertextSize: Self.ctSize, file: file, offset: 0, length: Self.ctSize)
        == .failed(.status(code: 503, retryAfterSeconds: nil)))
    #expect(
      try await client.queryUpload(target: relay, ciphertextSize: Self.ctSize)
        == .failed(.status(code: 410, retryAfterSeconds: nil)))
    #expect(
      try await client.get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: DataByteSink()) == .failed(.status(code: 401, retryAfterSeconds: nil)))
  }

  @Test(
    "should send nothing for a range outside the object, and read a short local file as a local failure"
  )
  func badRanges() async throws {
    try await start()
    let client = try client()

    for (offset, length) in [(0, 0), (-1, 10), (150, 51), (0, 201)] as [(Int64, Int64)] {
      #expect(
        try await client.put(
          target: relay, ciphertextSize: Self.ctSize, file: file, offset: offset, length: length)
          == .failed(.badRequest), "\(offset) \(length)")
    }
    #expect(
      try await client.put(target: relay, ciphertextSize: 87, file: file, offset: 0, length: 50)
        == .failed(.badRequest))
    #expect(
      try await client.get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: Self.ctSize,
        sink: DataByteSink()) == .failed(.badRequest))
    try Data(bytes.prefix(100)).write(to: file)
    #expect(
      try await client.put(
        target: relay, ciphertextSize: Self.ctSize, file: file, offset: 50, length: 100)
        == .failed(.localIo))

    #expect(server.requestCount == 0)
  }

  // MARK: - Downloads

  @Test("should GET a whole object without a Range and write it to the sink")
  func getWholeObject() async throws {
    try await start()
    respond(200, body: slice())
    let sink = DataByteSink()

    let result = try await client().get(
      target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0, sink: sink)

    #expect(result == .received(bytes: Self.ctSize))
    #expect(Array(sink.data) == bytes)
    let request = try await take()
    #expect(request.method == "GET")
    #expect(request.path == "/blob/v1/\(Self.handle)")
    #expect(request.header("Range") == nil)
    #expect(request.header("Authorization") == "Bearer \(Self.token)")
    #expect(request.header("Accept-Encoding") == "identity")
  }

  @Test("should resume a download with a Range to the end and take the 206 that starts there")
  func resumeDownload() async throws {
    try await start()
    respond(206, headers: [("Content-Range", "bytes 50-199/200")], body: slice(50..<200))
    let sink = DataByteSink()

    let result = try await client().get(
      target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 50, sink: sink)

    #expect(result == .received(bytes: 150))
    #expect(Array(sink.data) == slice(50..<200))
    #expect(try await take().header("Range") == "bytes=50-199")
  }

  @Test("should ask the relay for at most 8 MiB from an offset, with its token")
  func relayRange() async throws {
    try await start()
    let large: Int64 = 20 * 1024 * 1024
    respond(416)

    let result = try await client().get(
      target: relay, blobId: Self.blob, ciphertextSize: large, offset: 1, sink: DataByteSink())

    #expect(result == .failed(.status(code: 416, retryAfterSeconds: nil)))
    let request = try await take()
    #expect(request.path == "/blob/v1/\(Self.handle)")
    #expect(request.header("Range") == "bytes=1-\(Self.relayRange)")
    #expect(request.header("Authorization") == "Bearer \(Self.token)")
  }

  @Test(
    "should read a 200 to a ranged GET, a 206 to a whole one and a Content-Range that does not fit as malformed"
  )
  func malformedDownloads() async throws {
    try await start()
    let client = try client()

    respond(200, body: slice())
    #expect(
      try await client.get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 50,
        sink: DataByteSink()) == .failed(.malformed))

    respond(206, headers: [("Content-Range", "bytes 0-199/200")], body: slice())
    #expect(
      try await client.get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: DataByteSink()) == .failed(.malformed))

    for contentRange in [
      "bytes 40-199/200", "bytes 50-199/300", "bytes 50-199/*", "bytes 50-210/200",
      "bytes 50-49/200", "",
    ] {
      respond(
        206, headers: contentRange.isEmpty ? [] : [("Content-Range", contentRange)],
        body: slice(50..<200))
      let sink = DataByteSink()
      #expect(
        try await client.get(
          target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 50,
          sink: sink) == .failed(.malformed), "\(contentRange)")
      #expect(sink.data.isEmpty)
    }
  }

  @Test("should hand back what a shorter body carried")
  func shorterBody() async throws {
    try await start()
    respond(200, body: slice(0..<120))
    let sink = DataByteSink()

    #expect(
      try await client().get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: sink) == .received(bytes: 120))
    #expect(sink.data.count == 120)
  }

  // MARK: - The size cut-off

  @Test("should refuse a body whose Content-Length is over the granted size before reading it")
  func contentLengthOverGrant() async throws {
    try await start()
    respond(200, body: [UInt8](repeating: 0, count: Int(Self.ctSize) + 100))
    let sink = DataByteSink()

    #expect(
      try await client().get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: sink) == .failed(.tooLarge))
    #expect(sink.data.isEmpty)
  }

  @Test("should cut off a chunked body the moment it passes the granted size")
  func chunkedOverGrant() async throws {
    try await start()
    respond(200, body: bytes + [UInt8](repeating: 0, count: 64 * 1024)) { $0.chunkBytes = 1_000 }
    let sink = DataByteSink()

    #expect(
      try await client().get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: sink) == .failed(.tooLarge))
    #expect(Array(sink.data) == bytes)
  }

  @Test("should cut off a ranged body that passes its Content-Range")
  func rangedOverContentRange() async throws {
    try await start()
    respond(206, headers: [("Content-Range", "bytes 50-99/200")], body: slice(50..<200)) {
      $0.chunkBytes = 16
    }
    let sink = DataByteSink()

    #expect(
      try await client().get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 50,
        sink: sink) == .failed(.tooLarge))
    #expect(sink.data.count == 50)
  }

  @Test("should report a sink that cannot be written as a local failure")
  func brokenSink() async throws {
    try await start()
    respond(200, body: slice())

    #expect(
      try await client().get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: BrokenSink()) == .failed(.localIo))
  }

  // MARK: - What never leaves the app

  @Test(
    "should refuse in the client itself a request to a host outside the allowlist, before connecting"
  )
  func guardRefuses() async throws {
    try await start()
    let request = URLRequest(
      url: try #require(URL(string: other.origin + "/blob/v1/\(Self.handle)")))

    let failure = await #expect(throws: BlobHostRefusedError.self) {
      _ = try await self.client().blobSession.start(request)
    }

    #expect(failure?.reason == .notAllowed)
    #expect(other.requestCount == 0)
    // Nor does a request to Google's storage host, which no grant can name any more
    let storage = URLRequest(
      url: try #require(
        URL(string: "https://storage.googleapis.com/upload/storage/v1/b/nyx-blobs/o?upload_id=A")))
    let storageFailure = await #expect(throws: BlobHostRefusedError.self) {
      _ = try await self.client().blobSession.start(storage)
    }
    #expect(storageFailure?.reason == .notAllowed)
    #expect(
      failure.map { !$0.description.contains(other.origin.dropFirst("https://".count)) } == true)
  }

  @Test("should send nothing for a relay handle or token that breaks its pattern")
  func brokenRelayTargets() async throws {
    try await start()
    let client = try client()

    for target in [
      BlobTarget.relay(handle: "short", token: Self.token),
      .relay(handle: "Zq3k/9LmNoPqRsTuVwXy12", token: Self.token),
      .relay(handle: "..%2Forgs%2F_evil_xyzab", token: Self.token),
      .relay(handle: Self.handle, token: "short"),
      .relay(handle: Self.handle, token: "\(Self.token.dropLast(2))\r\n"),
    ] {
      #expect(
        try await client.put(
          target: target, ciphertextSize: Self.ctSize, file: file, offset: 0, length: Self.ctSize)
          == .failed(.refused))
      #expect(
        try await client.get(
          target: target, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
          sink: DataByteSink()) == .failed(.refused))
    }

    #expect(server.requestCount == 0)
  }

  @Test("should send nothing to the relay without an HTTPS mediator origin")
  func relayWithoutHttpsMediator() async throws {
    try await start()

    for mediator in [nil, origin.replacingOccurrences(of: "https://", with: "http://")] {
      let noRelay = BlobUrlPolicy(mediatorOrigin: mediator)

      let result = try await clientWith(try pins(tls.pin), policy: noRelay).put(
        target: relay, ciphertextSize: Self.ctSize, file: file, offset: 0, length: Self.ctSize)

      #expect(result == .failed(.refused))
    }
    #expect(server.requestCount == 0)
  }

  @Test("should send nothing to a host whose certificate matches no pin")
  func wrongPin() async throws {
    try await start()
    // The production mediator set, pinned for the local host: the chain is trusted but not pinned
    let isrg = CertificatePins.mediatorConfig.validPins()
    let wrongPin = clientWith(
      BlobHttpClientFactory.BlobPins(
        pinner: try CertificatePinner().adding(server.hostName, pins: isrg), enforced: true))

    #expect(
      try await wrongPin.put(
        target: relay, ciphertextSize: Self.ctSize, file: file, offset: 0,
        length: Self.ctSize) == .failed(.tls))
    #expect(
      try await wrongPin.get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: DataByteSink()) == .failed(.tls))

    #expect(server.requestCount == 0)
  }

  @Test(
    "should send nothing to a host without a pin where pins are enforced, and go on where they are not"
  )
  func unpinnedHost() async throws {
    try await start()

    #expect(
      try await clientWith(try pins()).queryUpload(target: relay, ciphertextSize: Self.ctSize)
        == .failed(.refused))
    #expect(server.requestCount == 0)

    respond(308)
    #expect(
      try await clientWith(try pins(enforced: false)).queryUpload(
        target: relay, ciphertextSize: Self.ctSize) == .incomplete(persistedBytes: 0))
    #expect(server.requestCount == 1)
  }

  @Test("should follow no redirect")
  func noRedirects() async throws {
    try await start()
    respond(302, headers: [("Location", "\(origin)/blob/v1/\(Self.blob)")])
    respond(301, headers: [("Location", "\(origin)/blob/v1/\(Self.blob)")])
    respond(307, headers: [("Location", "\(other.origin)/blob/v1/\(Self.handle)")])
    let client = try client()

    #expect(
      try await client.put(
        target: relay, ciphertextSize: Self.ctSize, file: file, offset: 0,
        length: Self.ctSize) == .failed(.status(code: 302, retryAfterSeconds: nil)))
    #expect(
      try await client.get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: DataByteSink()) == .failed(.status(code: 301, retryAfterSeconds: nil)))
    #expect(
      try await client.get(
        target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: DataByteSink()) == .failed(.status(code: 307, retryAfterSeconds: nil)))

    #expect(server.requestCount == 3)
    #expect(other.requestCount == 0)
  }

  // MARK: - Timeouts and cancellation

  @Test("should time out a response that does not start")
  func headTimeout() async throws {
    try await start()
    respond(200, body: slice()) { $0.withholdsHead = true }

    let result = try await clientWith(try pins(tls.pin), timeout: Self.shortTimeout).get(
      target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
      sink: DataByteSink())

    #expect(result == .failed(.timeout))
  }

  @Test("should time out a body that stalls")
  func bodyTimeout() async throws {
    try await start()
    respond(200, body: slice()) { $0.stallsAfter = 50 }

    let result = try await clientWith(try pins(tls.pin), timeout: Self.shortTimeout).get(
      target: relay, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
      sink: DataByteSink())

    #expect(result == .failed(.timeout))
  }

  @Test("should hand a cancelled caller its cancellation and end the call")
  func cancellation() async throws {
    try await start()
    respond(200, body: slice()) { $0.withholdsHead = true }
    let client = try client()
    let target = relay

    let call = Task {
      try await client.get(
        target: target, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: DataByteSink())
    }
    try #require(await waitUntil { self.server.requestCount == 1 })
    call.cancel()

    await #expect(throws: CancellationError.self) { try await call.value }
  }

  @Test("should end a call under way when the route turns to Tor")
  func cancelInFlight() async throws {
    try await start()
    respond(200, body: slice()) { $0.withholdsHead = true }
    let client = try client()
    let target = relay
    let call = Task {
      try await client.get(
        target: target, blobId: Self.blob, ciphertextSize: Self.ctSize, offset: 0,
        sink: DataByteSink())
    }
    try #require(await waitUntil { self.server.requestCount == 1 })

    await client.cancelInFlight()

    let result = try await call.value
    guard case .failed = result else {
      Issue.record("expected a failure, got \(result)")
      return
    }
  }
}

/// A sink whose every write fails: a full disk.
private final class BrokenSink: BlobByteSink {
  func write(_ bytes: UnsafeRawBufferPointer) throws {
    throw TestFailure("disk full")
  }
}

/// A URL protocol a configuration can carry, as a logging interceptor rides on an OkHttp builder.
final class RecordingURLProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { false }
}
