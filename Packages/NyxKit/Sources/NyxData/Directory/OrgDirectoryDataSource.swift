import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol

/// Outcome of a conditional `GET /orgs`.
enum DirectoryFetch: Sendable {
  /// A freshly verified document, with the `ETag` to revalidate it with next time.
  case fetched(VerifiedDirectoryDocument, etag: String?)

  /// The mediator confirmed the cached copy is still current.
  case notModified
}

/// What `OrgDirectoryRepositoryImpl` reads the directory through: `OrgDirectoryDataSource`, or a
/// test's stand-in for it, where nyx-android's tests mock the class.
protocol DirectoryFetching: Sendable {
  /// `OrgDirectoryDataSource.fetchDirectory(etag:minVersion:)`.
  func fetchDirectory(etag: String?, minVersion: Int64) async -> AppResult<DirectoryFetch>

  /// `OrgDirectoryDataSource.fetchOrganization(_:minVersion:)`.
  func fetchOrganization(_ orgId: String, minVersion: Int64) async -> AppResult<Organization>
}

/// Reads the signed organisation directory from the mediator (`docs/protocols/whistles.md`, "Signed
/// directory").
///
/// Every request goes through the `DirectoryTransport`, which is Tor to the mediator's onion
/// service: neither call, `GET /orgs` nor the `GET /orgs/{id}` made just before a whistle opens,
/// reaches the mediator's clearnet host from the phone's own address, where the mediator would see
/// the organisation next to the address a whistle account is about to connect from. The onion
/// address authenticates the service, so the document's trust is unchanged: the signature is still
/// checked against the key compiled into the app, for the clearnet mediator origin the document is
/// signed for (`MediatorOriginConfig`). No redirect is followed, and a `3xx` is a status these
/// calls do not take.
///
/// Nothing that fails verification is returned. The mediator is explicitly not trusted here: it
/// serves the bytes, but the trust anchor for them is compiled into the app
/// (`DirectoryTrustAnchors`), the body is size-capped before it is read, and an origin that could
/// not be resolved at all degrades to "unavailable" rather than to an error thrown.
///
/// Both calls answer with a result, never a throw: a caller cancelled while one runs gets its
/// `directoryUnavailable` with the `CancellationError` as its cause, and no log line.
public final class OrgDirectoryDataSource: DirectoryFetching, Sendable {
  static let pathOrgs = "/orgs"
  static let headerIfNoneMatch = "If-None-Match"
  static let headerETag = "ETag"
  static let httpNotModified = 304
  static let httpNotFound = 404

  /// 2 MiB. The real document is a few KiB per organisation; this is roughly a thousand entries,
  /// which is far past anything the directory is expected to hold.
  static let maxBodyBytes = 2 * 1_024 * 1_024

  private let transport: any DirectoryTransport
  private let verifier: SignedDirectoryVerifier
  private let originConfig: MediatorOriginConfig
  private let clock: any NyxClock
  private let log: NyxLog

  /// The data source over `transport`, which verifies every document against the trust anchors
  /// for `originConfig`'s origin; `clock` says whether a document has expired.
  public convenience init(
    transport: any DirectoryTransport, originConfig: MediatorOriginConfig,
    clock: any NyxClock = SystemClock()
  ) {
    self.init(
      transport: transport, verifier: SignedDirectoryVerifier(), originConfig: originConfig,
      clock: clock, log: NyxLog(.whistles))
  }

  init(
    transport: any DirectoryTransport, verifier: SignedDirectoryVerifier,
    originConfig: MediatorOriginConfig, clock: any NyxClock, log: NyxLog
  ) {
    self.transport = transport
    self.verifier = verifier
    self.originConfig = originConfig
    self.clock = clock
    self.log = log
  }

  /// `GET /orgs`, revalidated with `etag` when there is one.
  ///
  /// - Parameter minVersion: the highest `version` already verified on this device; a verified
  ///   document older than that is refused as a rollback. A document past its `expires_at` is
  ///   refused as `AppError.directoryExpired`.
  func fetchDirectory(etag: String?, minVersion: Int64) async -> AppResult<DirectoryFetch> {
    guard let origin = originConfig.origin else { return Self.originUnavailable() }
    let conditional = etag.map { !AndroidText.isBlank($0) } ?? false

    let headers = etag.flatMap { conditional ? [Self.headerIfNoneMatch: $0] : nil } ?? [:]

    return await execute(Self.pathOrgs, headers, conditional: conditional) { response, bytes in
      if response.statusCode == Self.httpNotModified {
        return .success(.notModified)
      }
      let document = try verifier.verify(
        bodyBytes: bytes, mediatorOrigin: origin, minVersion: minVersion,
        freshAt: clock.currentTimeMillis)
      return .success(
        .fetched(document, etag: response.value(forHTTPHeaderField: Self.headerETag)))
    }
  }

  /// `GET /orgs/{id}`: the refresh-before-open check (`docs/protocols/whistles.md`, "Signed
  /// directory").
  ///
  /// Deliberately unconditional: the whole point of this call is to learn whether the entry
  /// changed since the list was cached, so revalidating it against an `ETag` and being told "not
  /// modified" would answer the wrong question. `execute` therefore treats a 304 here as a
  /// protocol violation rather than a cache hit.
  ///
  /// Returns the single entry the signed document carries. A document that verifies but does not
  /// contain `orgId` is refused: an organisation that answers a request for one id with another
  /// is not something to open a whistle against.
  func fetchOrganization(_ orgId: String, minVersion: Int64) async -> AppResult<Organization> {
    guard SignedDirectoryVerifier.isOrganizationId(orgId) else {
      return .error(.validationError(message: "Organisation id has the wrong shape"))
    }

    guard let origin = originConfig.origin else { return Self.originUnavailable() }

    return await execute(Self.pathOrgs + "/" + orgId, [:], conditional: false) { _, bytes in
      let document = try verifier.verify(
        bodyBytes: bytes, mediatorOrigin: origin, minVersion: minVersion,
        freshAt: clock.currentTimeMillis)
      let orgs = document.directory.orgs
      guard orgs.count == 1, let organization = orgs.first else {
        return .error(
          .directorySignatureInvalid(
            message: "Single-entry document does not hold exactly one organisation"))
      }
      guard KotlinText.equals(organization.id, orgId) else {
        return .error(
          .directorySignatureInvalid(
            message: "Single-entry document is for a different organisation"))
      }
      return .success(organization)
    }
  }

  /// Runs the `GET` of `path` and hands a bounded 2xx body to `onBody`; maps everything else onto the two
  /// typed failures the whistle UI distinguishes.
  ///
  /// A transport, size or status failure is `AppError.directoryUnavailable` and is worth
  /// retrying. A document that arrived but did not verify is `AppError.directorySignatureInvalid`
  /// and is not: retrying a forgery just produces the same forgery. A document that verified but
  /// has expired is `AppError.directoryExpired`, which a newer document or a corrected device
  /// clock clears.
  ///
  /// - Parameter conditional: whether the request carried `If-None-Match`. A 304 answer to a
  /// request that did not ask for one is a mediator that is not following the whistles protocol,
  /// and treating it as a cache hit would hand `onBody` an empty body to verify.
  private func execute<T>(
    _ path: String,
    _ headers: [String: String],
    conditional: Bool,
    onBody: (HTTPURLResponse, Data) throws -> AppResult<T>
  ) async -> AppResult<T> {
    do {
      return try await transport.get(path: path, headers: headers) { response, body in
        switch response.statusCode {
        case Self.httpNotModified where conditional:
          return try onBody(response, Data())
        case Self.httpNotModified:
          return .error(
            .directoryUnavailable(message: "Directory answered 304 to an unconditional request"))
        case 200..<300:
          guard let bytes = try await Self.readBounded(response, body) else {
            log.warning("Directory response exceeded the \(Self.maxBodyBytes) byte cap")
            return .error(.directoryUnavailable(message: "Directory response is too large"))
          }
          return try onBody(response, bytes)
        case Self.httpNotFound:
          return .error(.directoryUnavailable(message: "Directory entry does not exist"))
        default:
          Diag.event(.directoryFail, (.status, response.statusCode))
          return .error(
            .directoryUnavailable(
              message: "Directory request failed with status \(response.statusCode)"))
        }
      }
    } catch DirectoryRejectedError.expired {
      log.warning("The organisation directory has expired")
      return .error(.directoryExpired())
    } catch let error as DirectoryRejectedError {
      // Deliberately loud: a document that fails verification is either a broken publish or an
      // attempt to steer a source at a DID we do not trust. The message is our own text, never
      // anything the document supplied.
      log.security("Rejected an organisation directory document: \(error.description)")
      return .error(.directorySignatureInvalid(message: error.description))
    } catch {
      if error is CancellationError || Task.isCancelled {
        return .error(
          .directoryUnavailable(
            message: "Could not reach the organisation directory", cause: CancellationError()))
      }
      // The reason or the code only: a URL error's description names the URL, and the entry
      // fetch's names the organisation.
      if let torError = error as? DirectoryTorError {
        log.warning("Directory request failed: \(torError.reason)")
      } else {
        let code = (error as? URLError)?.code.rawValue ?? NSURLErrorUnknown
        log.warning("Directory request failed: URLError \(code)")
      }
      Diag.event(.directoryFail, (.status, 0))
      return .error(
        .directoryUnavailable(message: "Could not reach the organisation directory", cause: error))
    }
  }

  /// The body, or nil when it is larger than `maxBodyBytes`.
  ///
  /// Checked twice on purpose. `Content-Length` is the cheap answer and is what an honest mediator
  /// sends, but it is also attacker-controlled and absent on a chunked response, so the read
  /// itself is bounded as well, and never pulls more than one byte past the cap into memory.
  /// Without this a hostile or misconfigured host could answer the directory request with an
  /// endless stream and take the process down out of memory.
  private static func readBounded(_ response: HTTPURLResponse, _ body: URLSession.AsyncBytes)
    async throws -> Data?
  {
    if response.expectedContentLength > Int64(maxBodyBytes) { return nil }

    var bytes: [UInt8] = []
    for try await byte in body {
      guard bytes.count < maxBodyBytes else { return nil }
      bytes.append(byte)
    }
    return Data(bytes)
  }

  private static func originUnavailable<T>() -> AppResult<T> {
    .error(.directoryUnavailable(message: "Mediator origin is not configured"))
  }
}
