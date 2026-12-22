import Foundation
import NyxBlobCrypto
import NyxNavia
import NyxNetwork

/// The blob transports' HTTP calls (`docs/protocols/attachments.md`, "Mediator control frames and
/// transport"): one PUT of a byte range of an upload, the status query of an upload, and one GET of
/// a download from an offset. The port of nyx-android's
/// `data/attachments/transfer/BlobHttpClient.kt`. Each call is a single attempt; resuming, chunk
/// sizes, retries and the attachments protocol checks belong to the transfer layer.
///
/// Every call works out its URL before anything is sent: a relay URL is built from a handle that
/// matches its pattern, on the pinned mediator origin. Its session is its own
/// (`BlobHttpClientFactory`): pinned, limited to the mediator origin by `BlobHostGuard`, logging nothing, following no redirect, with no cookies and no cache. A
/// download is cut off the moment it would pass what was granted: the object's `ct_size`, or the
/// range asked for. Bodies are asked for as they are (`Accept-Encoding: identity`), so no
/// decompression stands between the bytes counted and the bytes written; a response body is never
/// read whole, and one the call has no use for is not read at all.
///
/// A PUT's range is read from the file into memory before the request is sent, where OkHttp
/// streams it from the file: the uploader sends chunks of at most 8 MiB.
///
/// Every failure comes back as a result, and only a `CancellationError` is thrown; cancelling the
/// caller cancels the HTTP call. Nothing here logs but the trust check, which names a refused
/// host only, and no result, error or description carries a URL, a handle or a token.
public final class BlobHttpClient: BlobUploads, BlobDownloads, Sendable {
  private static let headerAuthorization = "Authorization"
  private static let headerContentRange = "Content-Range"
  private static let headerContentType = "Content-Type"
  private static let headerRange = "Range"
  private static let headerRetryAfter = "Retry-After"
  private static let headerAcceptEncoding = "Accept-Encoding"
  private static let identity = "identity"
  private static let octetStream = "application/octet-stream"

  private static let httpOK = 200
  private static let httpCreated = 201
  private static let httpPartial = 206
  private static let httpResumeIncomplete = 308

  /// The smallest object, an empty plaintext, and the largest, 100 MiB padded.
  private static let objectBytes: ClosedRange<Int64> = 88...104_883_272

  /// The largest range a relay GET asks for.
  static let relayMaxRangeBytes: Int64 = 8 * 1024 * 1024

  private static let copyBufferBytes = 64 * 1024

  /// A relay token: base64url of 32 bytes, 43 characters, safe in a header as it is.
  private static let relayTokenLength = 43

  private let sender: any BlobRequestSender
  private let urls: any BlobRelayUrls

  /// The app's client for `policy`: its own session with the blob pins, enforced in every build
  /// (`BlobHttpClientFactory.pins(debug:now:log:)`), and closed by `gate` while the route is Tor.
  public convenience init(policy: BlobUrlPolicy, gate: ClearnetGate) {
    let debug = !NetworkConfig.shouldEnableCertificatePinning()
    self.init(
      session: BlobHttpClientFactory.create(
        policy: policy, pins: BlobHttpClientFactory.pins(debug: debug), gate: gate),
      policy: policy)
  }

  convenience init(session: BlobSession, policy: BlobUrlPolicy) {
    self.init(sender: session, urls: policy)
  }

  /// A client that sends through `sender` to the relay objects `urls` names: a whistle account's
  /// transfers go through Tor to the mediator's onion relay, never the clearnet client above.
  public init(sender: any BlobRequestSender, urls: any BlobRelayUrls) {
    self.sender = sender
    self.urls = urls
  }

  /// The session of a client built by `init(policy:)`, for tests that check how it is built.
  var blobSession: BlobSession {
    guard let session = sender as? BlobSession else {
      preconditionFailure("not a client with a blob session")
    }
    return session
  }

  /// Cancels every call in flight, as the route turns to Tor.
  public func cancelInFlight() async {
    await blobSession.cancelInFlight()
  }

  /// PUTs bytes `offset` to `offset + length - 1` of the `ciphertextSize`-byte object, read from
  /// the same range of `file`, to the upload `target`, with `Content-Range: bytes a-b/ct_size`. A
  /// whole small object is one call with `offset` 0 and `length` `ciphertextSize`.
  public func put(
    target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64
  ) async throws -> BlobPutResult {
    guard Self.objectBytes.contains(ciphertextSize), offset >= 0, length >= 1,
      offset <= ciphertextSize - length
    else { return .failed(.badRequest) }
    guard Self.fileHolds(file, offset + length) else { return .failed(.localIo) }
    guard let url = relayUrl(target) else { return .failed(.refused) }
    guard let body = Self.read(file, offset: offset, length: length) else {
      return .failed(.localIo)
    }
    var request = upload(url, target, "bytes \(offset)-\(offset + length - 1)/\(ciphertextSize)")
    request.setValue(Self.octetStream, forHTTPHeaderField: Self.headerContentType)
    request.httpBody = body
    let result = try await execute(request) { response, _ in
      Self.putResult(response, ciphertextSize)
    } failed: {
      .failed($0)
    }
    let failure: BlobHttpFailure? = if case .failed(let failure) = result { failure } else { nil }
    noteBlob(upload: true, failure, size: length)
    return result
  }

  /// Asks the upload `target` how much of the `ciphertextSize`-byte object it holds: an empty PUT
  /// with `Content-Range: bytes */ct_size`. The empty body goes out with `Content-Length: 0`, as
  /// OkHttp's `EMPTY_BODY` does: `URLSession` writes that header for an empty `httpBody` itself
  /// (`BlobHttpClientTests.queryUpload` checks it on the wire).
  public func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult {
    guard Self.objectBytes.contains(ciphertextSize) else { return .failed(.badRequest) }
    guard let url = relayUrl(target) else { return .failed(.refused) }
    var request = upload(url, target, "bytes */\(ciphertextSize)")
    request.httpBody = Data()
    return try await execute(request) { response, _ in
      Self.putResult(response, ciphertextSize)
    } failed: {
      .failed($0)
    }
  }

  /// GETs the `ciphertextSize`-byte object `blobId` from the download `target`, from `offset` on,
  /// into `sink`, and returns how many bytes it wrote.
  ///
  /// From offset 0 it asks for the whole object and takes a `200`. From any later offset it asks
  /// for a range and takes only a `206` that starts there and names `ciphertextSize` as the total,
  /// at most 8 MiB. A response longer than
  /// what was asked for is refused by its `Content-Length` before a byte is read, and cut off the
  /// moment it passes it otherwise; `sink` then holds at most what was asked for, and the result
  /// is `BlobHttpFailure.tooLarge`. A shorter one is `BlobGetResult.received` with what came.
  public func get(
    target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64, sink: any BlobByteSink
  ) async throws -> BlobGetResult {
    guard Self.objectBytes.contains(ciphertextSize), offset >= 0, offset < ciphertextSize else {
      return .failed(.badRequest)
    }
    guard let url = relayUrl(target) else { return .failed(.refused) }
    let end = min(offset + Self.relayMaxRangeBytes, ciphertextSize) - 1
    let ranged = offset > 0
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue(Self.identity, forHTTPHeaderField: Self.headerAcceptEncoding)
    request.setValue(bearer(target), forHTTPHeaderField: Self.headerAuthorization)
    if ranged { request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: Self.headerRange) }
    let result = try await execute(request) { response, body in
      try await Self.getResult(response, body, ciphertextSize, offset, end, ranged, sink)
    } failed: {
      .failed($0)
    }
    switch result {
    case .received(let bytes): noteBlob(upload: false, nil, size: bytes)
    case .failed(let failure): noteBlob(upload: false, failure, size: 0)
    }
    return result
  }

  /// The one diagnostic line of a blob call: how it ended, the status the relay answered, and the
  /// size's bucket.
  private func noteBlob(upload: Bool, _ failure: BlobHttpFailure?, size: Int64) {
    let outcome =
      switch failure {
      case nil: 0
      case .badRequest: 1
      case .refused: 2
      case .tls: 3
      case .timeout: 4
      case .network: 5
      case .localIo: 6
      case .status: 7
      case .tooLarge: 8
      case .malformed: 9
      }
    var status = 0
    if case .status(let code, _)? = failure { status = code }
    Diag.event(
      upload ? .blobUp : .blobDown, (.outcome, outcome), (.status, status),
      (.size, Diag.bucket(Int(clamping: size))))
  }

  /// The relay URL of `target`, when its token can go into a header as it is.
  private func relayUrl(_ target: BlobTarget) -> URL? {
    switch target {
    case .relay(let handle, let token):
      guard Self.isRelayToken(token) else { return nil }
      return urls.relayUrl(handle)
    }
  }

  private func bearer(_ target: BlobTarget) -> String {
    switch target {
    case .relay(_, let token): "Bearer \(token)"
    }
  }

  private func upload(_ url: URL, _ target: BlobTarget, _ contentRange: String) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    request.setValue(contentRange, forHTTPHeaderField: Self.headerContentRange)
    request.setValue(Self.identity, forHTTPHeaderField: Self.headerAcceptEncoding)
    request.setValue(bearer(target), forHTTPHeaderField: Self.headerAuthorization)
    return request
  }

  /// `200` or `201` is complete; a `308` names what is stored by `Range: bytes=0-<last>`, or
  /// nothing by its absence.
  private static func putResult(_ response: HTTPURLResponse, _ ciphertextSize: Int64)
    -> BlobPutResult
  {
    switch response.statusCode {
    case httpOK, httpCreated:
      return .complete
    case httpResumeIncomplete:
      guard let range = response.value(forHTTPHeaderField: headerRange) else {
        return .incomplete(persistedBytes: 0)
      }
      guard let last = storedRangeLast(range), last < ciphertextSize else {
        return .failed(.malformed)
      }
      return .incomplete(persistedBytes: last + 1)
    default:
      return .failed(statusFailure(response))
    }
  }

  private static func getResult(
    _ response: HTTPURLResponse,
    _ body: URLSession.AsyncBytes,
    _ ciphertextSize: Int64,
    _ offset: Int64,
    _ end: Int64,
    _ ranged: Bool,
    _ sink: any BlobByteSink
  ) async throws -> BlobGetResult {
    let expected = ranged ? httpPartial : httpOK
    guard response.statusCode == expected else {
      let misread = response.statusCode == httpOK || response.statusCode == httpPartial
      return .failed(misread ? .malformed : statusFailure(response))
    }
    let limit: Int64
    if ranged {
      let served = servedRange(response.value(forHTTPHeaderField: headerContentRange) ?? "")
      guard let served, served.first == offset, served.last >= served.first, served.last <= end,
        served.total == ciphertextSize
      else { return .failed(.malformed) }
      limit = served.last - served.first + 1
    } else {
      limit = ciphertextSize
    }
    if response.expectedContentLength > limit { return .failed(.tooLarge) }
    return try await copyAtMost(body, limit, sink)
  }

  /// Copies at most `limit` bytes of `body` into `sink`, and fails as soon as one more byte is
  /// there.
  private static func copyAtMost(
    _ body: URLSession.AsyncBytes, _ limit: Int64, _ sink: any BlobByteSink
  ) async throws -> BlobGetResult {
    var bytes = body.makeAsyncIterator()
    var buffer = [UInt8](repeating: 0, count: copyBufferBytes)
    var buffered = 0
    var written: Int64 = 0
    func flush() throws(BlobLocalIoError) {
      guard buffered > 0 else { return }
      do {
        try buffer.withUnsafeBytes {
          try sink.write(UnsafeRawBufferPointer(rebasing: $0[..<buffered]))
        }
      } catch {
        throw BlobLocalIoError()
      }
      written += Int64(buffered)
      buffered = 0
    }
    while written + Int64(buffered) < limit, let byte = try await bytes.next() {
      buffer[buffered] = byte
      buffered += 1
      if buffered == buffer.count { try flush() }
    }
    try flush()
    if written == limit, try await bytes.next() != nil { return .failed(.tooLarge) }
    return .received(bytes: written)
  }

  /// Sends `request` and hands its response and its unread body to `read`; maps every failure
  /// to `failed`. The body's task is cancelled once `read` returns, which ends a body left unread,
  /// and cancelling the caller cancels the call, which ends a read or a write in progress.
  private func execute<Result>(
    _ request: URLRequest,
    read: (HTTPURLResponse, URLSession.AsyncBytes) async throws -> Result,
    failed: (BlobHttpFailure) -> Result
  ) async throws -> Result {
    do {
      let (body, response) = try await sender.start(request)
      defer { body.task.cancel() }
      return try await read(response, body)
    } catch {
      try Task.checkCancellation()
      return failed(Self.failure(of: error))
    }
  }

  /// What `error` says went wrong, in Android's order: a refusal before the request left, a local
  /// read or write, TLS, a timeout, and anything else.
  static func failure(of error: any Error) -> BlobHttpFailure {
    if error is BlobHostRefusedError { return .refused }
    if error is BlobLocalIoError { return .localIo }
    if error is BlobTrustRejectedError { return .tls }
    guard let error = error as? URLError else { return .network }
    switch error.code {
    case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
      .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
      .clientCertificateRejected, .clientCertificateRequired:
      return .tls
    case .timedOut:
      return .timeout
    default:
      return .network
    }
  }

  private static func statusFailure(_ response: HTTPURLResponse) -> BlobHttpFailure {
    .status(
      code: response.statusCode,
      retryAfterSeconds: response.value(forHTTPHeaderField: headerRetryAfter).flatMap {
        digits($0, maxCount: 9)
      })
  }

  /// Whether `file` is a regular file of at least `size` bytes.
  private static func fileHolds(_ file: URL, _ size: Int64) -> Bool {
    guard
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: file.path(percentEncoded: false)),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let fileSize = (attributes[.size] as? NSNumber)?.int64Value
    else { return false }
    return fileSize >= size
  }

  /// Bytes `offset` to `offset + length - 1` of `file`, or nil when reading it fails or it ends
  /// early.
  private static func read(_ file: URL, offset: Int64, length: Int64) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    do {
      try handle.seek(toOffset: UInt64(offset))
      var data = Data()
      while Int64(data.count) < length {
        let want = Int(min(length - Int64(data.count), Int64(copyBufferBytes)))
        guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else { return nil }
        data.append(chunk)
      }
      return data
    } catch {
      return nil
    }
  }

  private static func isRelayToken(_ token: String) -> Bool {
    let units = token.utf16
    return units.count == relayTokenLength
      && units.allSatisfy { unit in
        switch unit {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x5F, 0x2D: true
        default: false
        }
      }
  }

  /// `last` of `Range: bytes=0-<last>` of a `308`, matched whole.
  static func storedRangeLast(_ range: String) -> Int64? {
    let prefix = "bytes=0-"
    guard range.utf8.starts(with: prefix.utf8) else { return nil }
    return digits(String(range.utf8.dropFirst(prefix.utf8.count)) ?? "", maxCount: 15)
  }

  /// `Content-Range: bytes <first>-<last>/<total>` of a `206`, matched whole.
  static func servedRange(_ contentRange: String) -> (
    first: Int64, last: Int64, total: Int64
  )? {
    let prefix = "bytes "
    guard contentRange.utf8.starts(with: prefix.utf8),
      let rest = String(contentRange.utf8.dropFirst(prefix.utf8.count))
    else { return nil }
    let span = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    guard span.count == 2 else { return nil }
    let bounds = span[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard bounds.count == 2, let first = digits(String(bounds[0]), maxCount: 15),
      let last = digits(String(bounds[1]), maxCount: 15),
      let total = digits(String(span[1]), maxCount: 15)
    else { return nil }
    return (first, last, total)
  }

  /// `text` as a number when it is 1 to `maxCount` ASCII digits and nothing else: Android's
  /// `\d{1,n}` and `toLongOrNull()`, on ASCII digits only (`docs/parity.md`).
  static func digits(_ text: String, maxCount: Int) -> Int64? {
    let units = text.utf8
    guard (1...maxCount).contains(units.count),
      units.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
    else { return nil }
    return Int64(text)
  }
}

/// Writing a download to the caller's sink failed: the device, not the network.
struct BlobLocalIoError: Error, CustomStringConvertible {
  var description: String { "Writing a download failed" }
}

/// What one PUT of an upload came to (`docs/protocols/attachments.md`, "Mediator control frames and
/// transport"): the port of nyx-android's `BlobPutResult`.
public enum BlobPutResult: Sendable, Hashable, CustomStringConvertible {
  /// The object is complete: `200` or `201`.
  case complete

  /// The upload goes on from `persistedBytes`, what a `308` says is stored.
  case incomplete(persistedBytes: Int64)

  case failed(BlobHttpFailure)

  public var description: String {
    switch self {
    case .complete: "Complete"
    case .incomplete(let persistedBytes): "Incomplete(persistedBytes=\(persistedBytes))"
    case .failed(let failure): "Failed(failure=\(failure))"
    }
  }
}

/// What one GET of a download came to (`docs/protocols/attachments.md`, "Mediator control frames
/// and transport"): the port of nyx-android's `BlobGetResult`.
public enum BlobGetResult: Sendable, Hashable, CustomStringConvertible {
  /// `bytes` were written to the sink, from the offset asked for; the response ended there.
  case received(bytes: Int64)

  case failed(BlobHttpFailure)

  public var description: String {
    switch self {
    case .received(let bytes): "Received(bytes=\(bytes))"
    case .failed(let failure): "Failed(failure=\(failure))"
    }
  }
}

/// Why a blob HTTP call failed: the port of nyx-android's `BlobHttpFailure`. None of them names a
/// URL, a handle or a token.
public enum BlobHttpFailure: Sendable, Hashable, CustomStringConvertible {
  /// The arguments break the object's bounds; nothing was sent.
  case badRequest

  /// Nothing was sent: the URL is not one the app follows, the relay handle or token breaks its
  /// pattern, the mediator origin is missing or not HTTPS, or the build enforces pins and the host
  /// has none.
  case refused

  /// TLS failed, a certificate chain that matched no pin included; no byte of the request was
  /// sent.
  case tls

  /// A connect, read or write made no progress within its timeout.
  case timeout

  /// Any other network failure.
  case network

  /// Reading the upload's file, or writing the download to the sink, failed.
  case localIo

  /// The host answered `code`, which this call does not take as success: an error, or a redirect,
  /// which is never followed. `retryAfterSeconds` is `Retry-After` in whole seconds, when it is
  /// one.
  case status(code: Int, retryAfterSeconds: Int64?)

  /// The response was longer than what was asked for, and was cut off.
  case tooLarge

  /// A success the call cannot use: a `308` with a `Range` it cannot read, a `206` whose
  /// `Content-Range` does not start at the offset or names another total, a `200` to a ranged GET.
  case malformed

  public var description: String {
    switch self {
    case .badRequest: "BadRequest"
    case .refused: "Refused"
    case .tls: "Tls"
    case .timeout: "Timeout"
    case .network: "Network"
    case .localIo: "LocalIo"
    case .status(let code, let retryAfterSeconds):
      "Status(code=\(code), retryAfterSeconds=" + (retryAfterSeconds.map(String.init) ?? "null")
        + ")"
    case .tooLarge: "TooLarge"
    case .malformed: "Malformed"
    }
  }
}
