import Foundation
import NyxFoundation

/// What a request to the mediator's invite-key directory came to.
public enum KeyResult<Value: Sendable>: Sendable {
  case ok(Value)

  /// No value. `permanent` is true when no retry will help: the mediator does not serve
  /// `prekey/1`, has no such key (it expired), or answered with something that is not a key. A
  /// transient failure (no answer, no connection, a limit) is not permanent: the same request can
  /// be made again later.
  case failed(permanent: Bool)
}

extension KeyResult: Equatable where Value: Equatable {}

extension KeyResult {
  /// The same result with `transform` applied to a value.
  public func map<Mapped: Sendable>(_ transform: (Value) -> Mapped) -> KeyResult<Mapped> {
    switch self {
    case .ok(let value): .ok(transform(value))
    case .failed(let permanent): .failed(permanent: permanent)
    }
  }
}

/// The bodies of `prekey-put` and `prekey-get` and the strict reading of the `prekey` answer
/// (navia's `docs/protocol.md`, navia-server's `tests/fixtures/prekey/`): the ML-KEM key of a
/// pending QR or link invite, which the code carries only as a fingerprint. nyx-android's
/// `PrekeyCodec` and `MediatorInviteKeys`.
///
/// An answer is read strictly: a JSON object whose `did` is the one asked about, and for a get a
/// `kem` that is exactly 1184 bytes of canonical unpadded base64url. The key is public, but no DID
/// or key reaches a log line.
public enum PrekeyExchange {
  public static let typePut = "https://didcomm.org/navia/1.0/prekey-put"
  public static let typeGet = "https://didcomm.org/navia/1.0/prekey-get"
  public static let typePrekey = "https://didcomm.org/navia/1.0/prekey"

  private static let fieldDid = "did"
  private static let fieldKem = "kem"

  /// How one request is sent: the type and the body's members, answered with the control result.
  /// Each call is one frame under a fresh request id.
  public typealias Send =
    @Sendable (_ type: String, _ members: JSONObject) async throws ->
    ControlResult

  /// The members of a `prekey-put`, or nil for an empty `did` or a `kem` that is not 1184 bytes.
  public static func putMembers(did: String, kem: Data) -> JSONObject? {
    guard !did.isEmpty, kem.count == PeerBundle.kemBytes else { return nil }
    return JSONObject([fieldDid: .string(did), fieldKem: .string(Base64Url.encode(kem))])
  }

  /// The members of a `prekey-get`, or nil for an empty `did`.
  public static func getMembers(did: String) -> JSONObject? {
    did.isEmpty ? nil : JSONObject([fieldDid: .string(did)])
  }

  /// Whether `body` is the `prekey` answer to a put of `did`: the reply of a stored key, `did` and
  /// no `kem`.
  public static func isStoredReply(_ body: String, did: String) -> Bool {
    guard let object = object(of: body) else { return false }
    return JavaText.equals(object.optString(fieldDid), did)
  }

  /// The key `body` hands over for `did`, or nil when the answer is not what a get must get.
  public static func kem(of body: String, did: String) -> Data? {
    guard let object = object(of: body), JavaText.equals(object.optString(fieldDid), did),
      case .string(let text)? = object.opt(fieldKem)
    else { return nil }
    return Base64Url.decode(text, length: PeerBundle.kemBytes)
  }

  /// Stores `kem` for `did`. Stored only when the mediator answered with the `prekey` frame: a bare
  /// ACK comes from a mediator that does not serve `prekey/1` and means the key was not stored.
  public static func publish(did: String, kem: Data, send: Send) async throws -> KeyResult<Void> {
    guard let members = putMembers(did: did, kem: kem) else { return .failed(permanent: true) }
    let result = try await attempt(typePut, members, send)
    return read(result) { isStoredReply($0, did: did) ? () : nil }
  }

  /// The 1184-byte key stored for `did`.
  public static func fetch(did: String, send: Send) async throws -> KeyResult<Data> {
    guard let members = getMembers(did: did) else { return .failed(permanent: true) }
    let result = try await attempt(typeGet, members, send)
    return read(result) { kem(of: $0, did: did) }
  }

  /// One result as a `KeyResult`: `value` reads a `prekey` answer's body.
  static func read<Value>(_ result: ControlResult, _ value: (String) -> Value?) -> KeyResult<Value>
  {
    switch result {
    case .replied(let type, let body):
      if type == typePrekey, let read = value(body) { return .ok(read) }
      return .failed(permanent: true)
    // A bare ACK is a mediator that does not serve the type
    case .acked:
      return .failed(permanent: true)
    case .nacked(let code, _):
      return .failed(permanent: !transientCodes.contains(code))
    case .notSent(let reason):
      return .failed(permanent: reason == .featureNotListed || reason == .noSession)
    case .timedOut, .connectionLost:
      return .failed(permanent: false)
    }
  }

  private static let transientCodes: Set<NackCode> = [
    .rateLimited, .unavailable, .staleSession, .replayed,
  ]

  /// One request, asked again once, under a fresh request id (a get consumes a replay slot), when
  /// no answer came. A lost connection is not asked again: the retry would find none.
  private static func attempt(_ type: String, _ members: JSONObject, _ send: Send) async throws
    -> ControlResult
  {
    let first = try await send(type, members)
    return first == .timedOut ? try await send(type, members) : first
  }

  private static func object(of body: String) -> JSONObject? {
    try? JSONObject(parsing: body)
  }
}
