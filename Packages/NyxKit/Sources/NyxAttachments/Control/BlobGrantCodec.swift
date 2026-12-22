import Foundation
import NyxFoundation
import NyxProtocol

/// The bodies of the `blob-*` requests and the strict reading of their answers
/// (`docs/protocols/attachments.md`, "Mediator control frames and transport"), the part
/// `BlobControl` (the main account, over its socket) and `WhistleBlobControl` (a whistle account,
/// over its onion link) have in common: the port of nyx-android's `BlobGrantCodec`. What differs is
/// only who sends the frame: the request bodies are the same, plus a `target` for an onion account.
///
/// An answer is read strictly: a body that is a JSON object; each member the attachments protocol
/// names present and of its type, integers as JSON integers; the blob the request named; a
/// transport the request listed; a relay `url` that is exactly `/blob/v1/<handle>`; a relay token
/// of 32 bytes; a download's `ct_size` equal to the descriptor's. A member the attachments protocol
/// does not name is ignored. Texts are compared code unit for code unit, as Kotlin compares them.
/// No blob id, URL, handle or token reaches a log line.
enum BlobGrantCodec {
  static let typeUpload = "https://didcomm.org/navia/1.0/blob-upload"
  static let typeDownload = "https://didcomm.org/navia/1.0/blob-download"
  static let typeDelete = "https://didcomm.org/navia/1.0/blob-delete"
  static let typeUploadGrant = "https://didcomm.org/navia/1.0/blob-upload-grant"
  static let typeDownloadGrant = "https://didcomm.org/navia/1.0/blob-download-grant"
  static let typeDeleted = "https://didcomm.org/navia/1.0/blob-deleted"

  private static let fieldCiphertextSize = "ct_size"
  private static let fieldTransports = "transports"
  private static let fieldBlob = "blob"
  private static let fieldTransport = "transport"
  private static let fieldURL = "url"
  private static let fieldToken = "token"
  private static let fieldValidFor = "valid_for"
  private static let fieldRetentionDays = "retention_days"
  private static let fieldExpiresIn = "expires_in"

  /// The organisation an onion account's grant is for: an opener DID or a thread DID
  /// (`DEPLOYMENT.md`, "Blobs on the onion listener").
  private static let fieldTarget = "target"

  /// The smallest object, an empty plaintext, and the largest, 100 MiB padded.
  private static let ciphertextSizes: ClosedRange<Int64> = 88...104_883_272

  /// The longest a grant can last: one week.
  private static let maxValidForSeconds: Int64 = 604_800

  private static let secondsPerDay: Int64 = 86_400
  private static let tokenBytes = 32

  /// Kotlin's `Int.MAX_VALUE`, the largest `retention_days` Android reads into its `Int`.
  private static let maxRetentionDays = Int64(Int32.max)

  /// The members of a `blob-upload` for an object of `ciphertextSize` bytes over `transports`, and
  /// for `target`, the organisation, when the sender is an onion account; nil when the request
  /// breaks the attachments protocol and is not to be sent.
  static func uploadMembers(
    ciphertextSize: Int64, transports: [BlobTransport], target: String? = nil
  ) -> JSONObject? {
    guard ciphertextSizes.contains(ciphertextSize), isTransportList(transports) else { return nil }
    return naming(
      target,
      in: JSONObject([
        fieldCiphertextSize: .integer(ciphertextSize),
        fieldTransports: .array(transportsOf(transports)),
      ]))
  }

  /// The members of a `blob-download` for `blobId` of `ciphertextSize` bytes; nil when the request
  /// breaks the attachments protocol.
  static func downloadMembers(
    blobId: String, ciphertextSize: Int64, transports: [BlobTransport], target: String? = nil
  ) -> JSONObject? {
    guard BlobId.isValid(blobId), ciphertextSizes.contains(ciphertextSize),
      isTransportList(transports)
    else { return nil }
    return naming(
      target,
      in: JSONObject([
        fieldBlob: .string(blobId), fieldTransports: .array(transportsOf(transports)),
      ]))
  }

  /// The members of a `blob-delete` of `blobId`; nil when it is not a blob id.
  static func deleteMembers(blobId: String) -> JSONObject? {
    BlobId.isValid(blobId) ? JSONObject([fieldBlob: .string(blobId)]) : nil
  }

  /// The upload grant `body` makes, for a request that listed `transports`.
  static func uploadGrantOf(_ body: JSONObject, transports: [BlobTransport]) throws
    -> BlobUploadGrant
  {
    let blobId = try blobOf(body)
    let transport = try transportOf(body, transports)
    let target = try targetOf(body, transport)
    let validFor = try validForOf(body)
    guard let retentionDays = integer(body, fieldRetentionDays),
      (1...maxRetentionDays).contains(retentionDays)
    else { throw Rejected(.validity) }
    return BlobUploadGrant(
      blobId: blobId, target: target, validForSeconds: validFor, retentionDays: Int(retentionDays))
  }

  /// The download grant `body` makes, for a request for `blobId` of `ciphertextSize` bytes that
  /// listed `transports`.
  static func downloadGrantOf(
    _ body: JSONObject, blobId: String, ciphertextSize: Int64, transports: [BlobTransport]
  ) throws -> BlobDownloadGrant {
    guard sameText(try blobOf(body), blobId) else { throw Rejected(.blob) }
    let transport = try transportOf(body, transports)
    let target = try targetOf(body, transport)
    guard integer(body, fieldCiphertextSize) == ciphertextSize else {
      throw Rejected(.ciphertextSize)
    }
    let validFor = try validForOf(body)
    guard let expiresIn = integer(body, fieldExpiresIn), expiresIn >= 0,
      expiresIn % secondsPerDay == 0
    else { throw Rejected(.validity) }
    return BlobDownloadGrant(
      blobId: blobId, target: target, ciphertextSize: ciphertextSize, validForSeconds: validFor,
      expiresInSeconds: expiresIn)
  }

  /// Checks that `body` is the `blob-deleted` of `blobId`.
  static func deletedOf(_ body: JSONObject, blobId: String) throws {
    guard sameText(try blobOf(body), blobId) else { throw Rejected(.blob) }
  }

  /// Reads `body` as a JSON object and hands it to `read`: its value, or the
  /// `BlobControlFailure.badReply` it breaks.
  static func readReply<Value: Sendable>(
    _ body: String, log: NyxLog, _ read: (JSONObject) throws -> Value
  ) -> BlobControlResult<Value> {
    let fields: JSONObject
    do {
      fields = try JSONObject(parsing: body)
    } catch {
      return badReply(.body, log: log)
    }
    do {
      return .success(try read(fields))
    } catch let rejected as Rejected {
      return badReply(rejected.problem, log: log)
    } catch {
      // Nothing of the error: it can quote the reply
      log.warning("Mediator reply could not be read")
      return badReply(.body, log: log)
    }
  }

  static func badReply<Value: Sendable>(_ problem: BlobControlFailure.Problem, log: NyxLog)
    -> BlobControlResult<Value>
  {
    log.warning("Mediator reply refused: \(problem.rawValue)")
    return .failed(.badReply(problem))
  }

  /// `not_callable` is a calls code the mediator never sends for `blob-*`, read like a code the
  /// type does not define.
  static func codeOf(_ code: NackCode) -> NackCode {
    code == .notCallable ? .unavailable : code
  }

  /// Whether `text` and `other` are the same code units, as Kotlin's `==` compares strings.
  static func sameText(_ text: String, _ other: String) -> Bool {
    text.utf16.elementsEqual(other.utf16)
  }

  /// The last segment of a type, `blob-upload` of `https://didcomm.org/navia/1.0/blob-upload`.
  static func shortName(of type: String) -> String {
    guard let slash = type.lastIndex(of: "/") else { return type }
    return String(type[type.index(after: slash)...])
  }

  private static func naming(_ target: String?, in members: JSONObject) -> JSONObject {
    var object = members
    if let target { object.put(fieldTarget, target) }
    return object
  }

  private static func blobOf(_ body: JSONObject) throws -> String {
    guard let blob = string(body, fieldBlob), BlobId.isValid(blob) else {
      throw Rejected(.blob)
    }
    return blob
  }

  private static func transportOf(_ body: JSONObject, _ listed: [BlobTransport]) throws
    -> BlobTransport
  {
    guard let transport = BlobTransport.fromWire(string(body, fieldTransport)),
      listed.contains(transport)
    else { throw Rejected(.transport) }
    return transport
  }

  /// The grant's target: for the relay the handle of a `url` that is exactly
  /// `/blob/v1/<handle>`, and its 32-byte `token`.
  private static func targetOf(_ body: JSONObject, _ transport: BlobTransport) throws
    -> BlobTarget
  {
    guard let url = string(body, fieldURL) else { throw Rejected(.url) }
    switch transport {
    case .relay:
      guard let handle = BlobUrlPolicy.relayHandleOf(url) else { throw Rejected(.url) }
      guard let token = string(body, fieldToken), Base64Url.decode(token, length: tokenBytes) != nil
      else { throw Rejected(.token) }
      return .relay(handle: handle, token: token)
    }
  }

  private static func validForOf(_ body: JSONObject) throws -> Int64 {
    guard let validFor = integer(body, fieldValidFor), (1...maxValidForSeconds).contains(validFor)
    else { throw Rejected(.validity) }
    return validFor
  }

  private static func isTransportList(_ transports: [BlobTransport]) -> Bool {
    !transports.isEmpty && Set(transports).count == transports.count
  }

  private static func transportsOf(_ transports: [BlobTransport]) -> JSONArray {
    JSONArray(transports.map(\.wire))
  }

  /// The member `name` when it is a string; JSON `null` and every other type read as absent.
  private static func string(_ body: JSONObject, _ name: String) -> String? {
    body.opt(name)?.stringValue
  }

  /// The member `name` when it is a JSON integer that fits a `Long`: a `1e3` or a `30.0` is a
  /// double, and reads as absent.
  private static func integer(_ body: JSONObject, _ name: String) -> Int64? {
    body.opt(name)?.integerValue
  }

  /// Carries a broken member out of a reply's reader; it is not an error.
  private struct Rejected: Error {
    let problem: BlobControlFailure.Problem

    init(_ problem: BlobControlFailure.Problem) {
      self.problem = problem
    }
  }
}
