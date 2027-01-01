import Foundation
import NyxFoundation

/// Pure parsing of the bodies of the mediator's direct frames, the control plane's part of
/// `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle": the session in the
/// ACK of the connection AUTH, the NACK, and the `request_id` of a content reply. The port of
/// nyx-android's `data/websocket/control/MediatorDirectFrame.kt`. Each reads the body text the
/// Navia FFI hands over and never throws; a body that is not a JSON object reads as carrying
/// nothing.
///
/// navia-server writes these bodies in `control/mod.rs`: the NACK as
/// `{"ids":[...],"code":...,"retry_after_s"?:...}` and the session as
/// `{"nonce":...,"features":[...]}`.
public enum MediatorDirectFrame {
  private static let fieldSession = "session"
  private static let fieldNonce = "nonce"
  private static let fieldFeatures = "features"
  private static let fieldMinClient = "min_client"
  private static let fieldRecommendedClient = "recommended_client"
  private static let fieldLatestClient = "latest_client"
  private static let fieldPay = "pay"
  private static let fieldPayEnforce = "enforce"
  private static let fieldPayEpoch = "epoch"
  private static let fieldPayNextFrom = "next_from"
  private static let fieldType = "type"
  private static let fieldChallenge = "challenge"
  private static let fieldCode = "code"
  private static let fieldRetryAfter = "retry_after_s"
  private static let fieldRequestID = "request_id"
  private static let fieldPow = "pow"
  private static let fieldAlg = "alg"
  private static let fieldBitsKnown = "bits_known"
  private static let fieldBitsNew = "bits_new"
  private static let fieldBitsBox = "bits_box"

  /// The most bits a hello may offer on the wire: a whole number in `0...64`.
  private static let maxOfferedBits: Int64 = 64

  /// The type of the plaintext frame the mediator opens every socket with.
  public static let typeHello = "https://didcomm.org/navia/1.0/hello"

  /// The longest challenge taken: 16 random bytes in unpadded base64url are 22 characters, so this
  /// is generous.
  private static let maxChallengeLength = 128

  /// The longest frame read as a hello: the real one is under 100 characters.
  private static let maxHelloFrameLength = 1024

  /// The type of the mediator's plaintext answer to the AUTH of a closed DID (navia's
  /// `docs/protocol.md`, 5.2).
  public static let typeClosed = "https://didcomm.org/navia/1.0/closed"

  /// The longest frame read as a `closed` refusal: a closing of a DID of 1000 bytes is 1428
  /// characters.
  private static let maxClosedFrameLength = 2048
  private static let fieldClosed = "closed"

  /// The largest `min_client` the wire carries: a `u32`.
  private static let maxMinClient: Int64 = 0xFFFF_FFFF

  /// The longest nonce taken, as the mediator takes a control frame's `id` of 1–128 printable
  /// ASCII characters.
  private static let maxNonceLength = 128

  /// A NACK's body.
  public struct Nack: Sendable, Equatable, CustomStringConvertible {
    /// The ids of the frames it refuses, read by the rule of an ACK's `body.ids`
    /// (`MediatorEnvelope.ackIDs(_:)`).
    public let ids: [String]

    /// What the mediator refused the frames for.
    public let code: NackCode

    /// `retry_after_s` when it is a positive whole number and `code` may carry one
    /// (`NackCode.mayCarryRetryAfter`); nil otherwise.
    public let retryAfterSeconds: Int64?

    /// `closed`, beside `gone`: the DID forwarded to was closed by its own signature.
    public let closed: Bool

    public init(ids: [String], code: NackCode, retryAfterSeconds: Int64?, closed: Bool = false) {
      self.ids = ids
      self.code = code
      self.retryAfterSeconds = retryAfterSeconds
      self.closed = closed
    }

    /// The code, the number of ids and the wait; the ids themselves stay out of the log.
    public var description: String {
      "Nack(code=\(code.rawValue), ids=\(ids.count), retryAfterSeconds="
        + (retryAfterSeconds.map(String.init) ?? "null") + ")"
    }
  }

  /// The session in `ackBody`, the body of the ACK of a connection AUTH, or nil when it carries
  /// none: `session` is not an object, or its `nonce` is not a string of 1–128 printable ASCII
  /// characters (`!`–`~`). The nonce is opaque here and goes back as it came. Of `features`, the
  /// string entries this app knows are kept and every other entry skipped; a missing or ill-typed
  /// `features` lists nothing. `aheadMillis` is this phone's clock ahead of the mediator's on the
  /// connection, or nil when it is not known.
  public static func sessionOf(_ ackBody: String, aheadMillis: Int64? = nil) -> MediatorSession? {
    guard let session = objectOf(ackBody)?.optJSONObject(fieldSession),
      case .string(let nonce) = session.opt(fieldNonce),
      (1...maxNonceLength) ~= nonce.utf16.count,
      nonce.utf16.allSatisfy({ (0x21...0x7E) ~= $0 })
    else { return nil }

    var features: Set<MediatorFeature> = []
    if let listed = session.optJSONArray(fieldFeatures) {
      for index in 0..<listed.count {
        if case .string(let name) = listed[index], let feature = MediatorFeature.fromWire(name) {
          features.insert(feature)
        }
      }
    }
    return MediatorSession(
      nonce: nonce, features: features, minClient: buildOf(session, fieldMinClient),
      recommendedClient: buildOf(session, fieldRecommendedClient),
      latestClient: buildOf(session, fieldLatestClient),
      pay: payOf(session, aheadMillis: aheadMillis))
  }

  /// The `pay` member of `session`: the month that is current and the first day of the next
  /// month's window, or nil when it is missing or not of that shape.
  private static func payOf(_ session: JSONObject, aheadMillis: Int64?) -> MediatorSession.Pay? {
    guard let pay = session.optJSONObject(fieldPay),
      case .string(let epoch) = pay.opt(fieldPayEpoch),
      case .string(let nextFrom) = pay.opt(fieldPayNextFrom)
    else { return nil }
    var enforce = false
    if case .bool(let value) = pay.opt(fieldPayEnforce) { enforce = value }
    return MediatorSession.Pay(
      enforce: enforce, epoch: epoch, nextFrom: nextFrom, aheadMillis: aheadMillis)
  }

  /// The challenge of `frame`, the mediator's hello (`{"type": typeHello, "challenge":
  /// "<b64url>"}`), or nil when `frame` is not one: not a JSON object, another type, or a
  /// `challenge` that is not a string of 1–128 characters of the base64url alphabet. The challenge
  /// is opaque here and goes back as it came.
  public static func helloChallengeOf(_ frame: String) -> String? {
    guard frame.utf16.count <= maxHelloFrameLength, let fields = objectOf(frame),
      case .string(let type) = fields.opt(fieldType), type.utf8.elementsEqual(typeHello.utf8),
      case .string(let challenge) = fields.opt(fieldChallenge),
      (1...maxChallengeLength) ~= challenge.utf16.count,
      challenge.utf16.allSatisfy(isBase64URL)
    else { return nil }
    return challenge
  }

  /// The proof-of-work offer of `frame`, the hello of the mediator's onion listener (`"pow":
  /// {"alg": "sha256", "bits_known": <n>, "bits_new": <n>, "bits_box": <n>}`), or nil when `frame`
  /// is not a hello or carries none. The numbers are whole numbers in `0...64`, `bits_box` being
  /// optional (a hello that names none leaves a new mailbox without a price); anything else is no
  /// offer. The algorithm is returned as written, so the caller refuses one it does not know.
  public static func helloPowOf(_ frame: String) -> PowOffer? {
    guard helloChallengeOf(frame) != nil, let fields = objectOf(frame),
      case .object(let pow) = fields.opt(fieldPow),
      case .string(let alg) = pow.opt(fieldAlg),
      case .integer(let known) = pow.opt(fieldBitsKnown), (0...maxOfferedBits) ~= known,
      case .integer(let new) = pow.opt(fieldBitsNew), (0...maxOfferedBits) ~= new
    else { return nil }
    var box: Int?
    if let named = pow.opt(fieldBitsBox) {
      guard case .integer(let bits) = named, (0...maxOfferedBits) ~= bits else { return nil }
      box = Int(bits)
    }
    return PowOffer(alg: alg, bitsKnown: Int(known), bitsNew: Int(new), bitsBox: box)
  }

  /// The closing of `frame`, the mediator's plaintext answer to the AUTH of a closed DID
  /// (`{"type": typeClosed, "closing": "<b64url>"}`), or nil when `frame` is not one. Anybody who
  /// reaches the mediator can write such a frame: it says something only once the closing verifies
  /// for our own DID.
  public static func closingOf(_ frame: String) -> Data? {
    guard frame.utf16.count <= maxClosedFrameLength, let fields = objectOf(frame),
      case .string(let type) = fields.opt(fieldType), type.utf8.elementsEqual(typeClosed.utf8),
      case .string(let closing) = fields.opt("closing")
    else { return nil }
    return Base64Url.decode(closing)
  }

  private static func isBase64URL(_ unit: UInt16) -> Bool {
    (0x41...0x5A) ~= unit || (0x61...0x7A) ~= unit || (0x30...0x39) ~= unit || unit == 0x2D
      || unit == 0x5F
  }

  /// The build threshold `field` of `session` (`min_client`, `recommended_client`,
  /// `latest_client`): a whole number in `0...u32::MAX`. Missing, ill-typed or out of range reads
  /// as 0, which asks for no build: a value this app cannot trust must not lock it out of sending
  /// or raise a notice.
  private static func buildOf(_ session: JSONObject, _ field: String) -> Int64 {
    guard case .integer(let value) = session.opt(field), (0...maxMinClient) ~= value
    else { return 0 }
    return value
  }

  /// The NACK in `body`. A `code` that is missing, not a string, or not spelled exactly as one of
  /// the ten reads as `NackCode.unavailable`. `retry_after_s` is kept only as a whole number that
  /// org.json reads as an `Int` or a `Long`, above zero, beside a code that may carry it: a
  /// fraction, a numeric string and a number past the `Long` range are dropped rather than
  /// coerced.
  public static func nackOf(_ body: String) -> Nack {
    let fields = objectOf(body)
    var wireCode: String?
    if case .string(let text) = fields?.opt(fieldCode) { wireCode = text }
    let code = NackCode.fromWire(wireCode)
    var retryAfter: Int64?
    if case .integer(let seconds) = fields?.opt(fieldRetryAfter), seconds > 0,
      code.mayCarryRetryAfter
    {
      retryAfter = seconds
    }
    return Nack(
      ids: MediatorEnvelope.ackIDs(body), code: code, retryAfterSeconds: retryAfter,
      closed: code == .gone && fields?.opt(fieldClosed) == .bool(true))
  }

  /// The `request_id` by which a content reply names the request it answers, or nil when it is
  /// missing, blank or not a string.
  public static func requestIDOf(_ body: String) -> String? {
    guard case .string(let requestID) = objectOf(body)?.opt(fieldRequestID),
      !JavaText.isKotlinBlank(requestID)
    else { return nil }
    return requestID
  }

  private static func objectOf(_ text: String) -> JSONObject? {
    try? JSONObject(parsing: text)
  }
}

/// The proof of work a hello asks of an AUTH: `alg`, and the leading zero bits for an account the
/// mediator knows (`bitsKnown`), one it does not (`bitsNew`) and a new mailbox (`bitsBox`, which the
/// mediator names only on a listener that takes mailboxes).
public struct PowOffer: Sendable, Hashable {
  public let alg: String
  public let bitsKnown: Int
  public let bitsNew: Int
  public let bitsBox: Int?

  public init(alg: String, bitsKnown: Int, bitsNew: Int, bitsBox: Int? = nil) {
    self.alg = alg
    self.bitsKnown = bitsKnown
    self.bitsNew = bitsNew
    self.bitsBox = bitsBox
  }
}

/// The session the mediator hands one connection in the ACK of the AUTH that opened it
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): the port of
/// nyx-android's `data/websocket/control/MediatorSession.kt`. The mediator mints a new one for
/// every connection, a reconnect of the same DID included.
public struct MediatorSession: Sendable, Hashable {
  /// What every control frame on that connection carries back as `body.session`. It binds a frame
  /// to this connection, so the description, the debug description and the mirror leave it out
  /// and no log line carries it.
  public let nonce: String

  /// What the mediator serves on this connection. A name this app does not know is left out; `[]`,
  /// which navia-server 1.2.8 sends, gives the empty set.
  public let features: Set<MediatorFeature>

  /// The oldest build of this app's platform whose forwards the mediator takes, a `u32`; 0 when it
  /// asks for none, or the ACK named none. The mediator never refuses the AUTH for it: it refuses
  /// forwards of a build below it, with a NACK of `update_required`.
  public let minClient: Int64

  /// The build from which an update is urgent (a security fix), a `u32`; 0 for none. Builds below
  /// it still send and receive.
  public let recommendedClient: Int64

  /// The newest build of this app's platform, a `u32`; 0 for none.
  public let latestClient: Int64

  /// What the session says of the payment tokens, when it lists `pay/1`.
  public let pay: Pay?

  /// The `pay` member of the session: whether the mediator refuses unmarked forwards, the month
  /// that is current (`YYYY-MM`) and the first day (`YYYY-MM-DD`) tokens of the next month are
  /// accepted from, all by the mediator's clock when the connection opened. `aheadMillis` is how far
  /// this phone's clock ran ahead of that one then, nil when the mediator did not say its time.
  public struct Pay: Sendable, Hashable {
    public let enforce: Bool
    public let epoch: String
    public let nextFrom: String
    public let aheadMillis: Int64?

    public init(enforce: Bool, epoch: String, nextFrom: String, aheadMillis: Int64? = nil) {
      self.enforce = enforce
      self.epoch = epoch
      self.nextFrom = nextFrom
      self.aheadMillis = aheadMillis
    }
  }

  public init(
    nonce: String, features: Set<MediatorFeature>, minClient: Int64 = 0,
    recommendedClient: Int64 = 0, latestClient: Int64 = 0, pay: Pay? = nil
  ) {
    self.nonce = nonce
    self.features = features
    self.minClient = minClient
    self.recommendedClient = recommendedClient
    self.latestClient = latestClient
    self.pay = pay
  }
}

extension MediatorSession: CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  /// The features, in their declaration order; never the nonce.
  public var description: String {
    let listed = MediatorFeature.allCases.filter(features.contains).map(\.rawValue)
    return "MediatorSession(features=[\(listed.joined(separator: ", "))], minClient=\(minClient), "
      + "recommendedClient=\(recommendedClient), latestClient=\(latestClient))"
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "features": features, "minClient": minClient, "recommendedClient": recommendedClient,
        "latestClient": latestClient,
      ], displayStyle: .struct)
  }
}

/// One authenticated connection to the mediator, as the control plane sees it.
///
/// A connection without a session, or without a feature, is a fact about that connection only:
/// the next one can list more. Callers that judge a feature over several connections, such as
/// attachments' two-connection rule (`docs/protocols/attachments.md`, "Mediator control frames and
/// transport"), tell connections apart by `id`.
public struct MediatorConnection: Sendable, Hashable, CustomStringConvertible {
  /// The connection generation of the socket manager that authenticated: every dial attempt gets
  /// a new one, so no two connections share it.
  public let id: Int

  /// The session the AUTH ACK carried, or nil when it carried none, as from a mediator before
  /// navia-server 1.2.8. Such a connection is sent no control frame.
  public let session: MediatorSession?

  public init(id: Int, session: MediatorSession?) {
    self.id = id
    self.session = session
  }

  /// True when this connection's session lists `feature`; never without a session.
  public func lists(_ feature: MediatorFeature) -> Bool {
    session?.features.contains(feature) == true
  }

  /// The id and the session's description, which leaves the nonce out.
  public var description: String {
    "MediatorConnection(id=\(id), session=\(session.map(\.description) ?? "null"))"
  }
}

/// A feature the mediator can list in a connection's session (`docs/protocols/whistles.md`,
/// "Transport: one socket over Tor per whistle", "The connection's session"). A control type, or an
/// advertise member, goes out only on a connection whose session lists its feature: a mediator ACKs
/// a type it does not serve like any other unknown frame, so an ACK proves nothing for a type whose
/// feature is not listed.
///
/// The raw value is the name the session lists the feature under.
public enum MediatorFeature: String, Sendable, CaseIterable {
  /// Blob grants and transports, `navia/1.0/blob-*` (`docs/protocols/attachments.md`).
  case blob = "blob/1"

  /// `navia/1.0/did-close`, which closes a DID with its own closing (navia's `docs/protocol.md`,
  /// 5.15).
  case close = "close/1"

  /// `navia/1.0/call-relay`, the call lane, `navia/1.0/call-auth` on a mailbox link, and the
  /// advertise members `call` and `call_auth` (`docs/protocols/calls.md`, "Mediator control
  /// plane").
  case call = "call/2"

  /// `navia/1.0/gcall-open`: the pay-gated opening of a group call room, and the `POST /gcall/join`
  /// of the same server (`docs/protocols/group-calls.md`, "Mediator").
  case gcall = "gcall/1"

  /// `navia/1.0/ice-servers-request`, `ice-servers` and `ice-servers-release`
  /// (`docs/protocols/calls.md`, "Mediator control plane").
  case iceServers = "ice-servers/1"

  /// `navia/1.0/push-register` and `push-unregister`, and the advertise members `class` and
  /// `wake` (`docs/protocols/push.md`, "Registration").
  case push = "push/1"

  /// `push-register` and `push-unregister` for the platforms `apns` and `apns-voip`. The mediator
  /// lists it only with `push` and only when APNs is configured on the server; without it a
  /// registration for those platforms is NACKed as `invalid`.
  case apns = "apns/1"

  /// `navia/1.0/prekey-put`, `prekey-get` and the `prekey` answer: the mediator keeps the ML-KEM
  /// key of a pending QR or link invite for the scanner (navia's `docs/protocol.md`). Listed
  /// on clearnet and main-account onion sessions, never to a whistle's.
  case prekey = "prekey/1"

  /// `navia/1.0/slot-put`, `slot-take`, `slot-drop` and the `slot` answer: the mediator keeps the
  /// sealed invite of a one-time word code for a day (`docs/protocols/word-codes.md`).
  case slot = "slot/1"

  /// `navia/1.0/fund` and `funded`, and the `payment_required` refusal (`docs/protocols/pay.md`).
  /// Never listed for a whistle's session.
  case pay = "pay/1"

  /// The feature the session lists as `name`, or nil for a name this app does not know, which it
  /// ignores.
  public static func fromWire(_ name: String) -> MediatorFeature? {
    MediatorFeature(rawValue: name)
  }
}

/// The `code` of the mediator's NACK, `https://didcomm.org/navia/1.0/nack`
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): the port of
/// nyx-android's `domain/websocket/model/NackCode.kt`, with the nine codes navia-server's
/// `control/mod.rs` writes. A NACKed frame had no effect, save the two exceptions the protocol
/// names under "Control frames".
///
/// The raw value is the code as the NACK spells it.
public enum NackCode: String, Sendable, CaseIterable {
  /// The `id` or the body fails validation.
  case invalid

  /// `body.session` is not this connection's nonce.
  case staleSession = "stale_session"

  /// The id was already processed; nothing was done again.
  case replayed

  /// Not allowed for this sender or account.
  case forbidden

  /// Over the frame budget (`docs/protocols/attachments.md`, "Limits").
  case tooLarge = "too_large"

  /// Over a limit; the NACK may say when to retry.
  case rateLimited = "rate_limited"

  /// The target no longer exists.
  case gone

  /// The call target is not callable (`docs/protocols/calls.md`, "Mediator control plane").
  case notCallable = "not_callable"

  /// The connection's build is older than the mediator's `min_client` for its platform. Only a
  /// forward is refused for it; the connection still receives, ACKs and advertises. It carries no
  /// `retry_after_s`: it ends when the app is updated, or the mediator lowers `min_client`.
  case updateRequired = "update_required"

  /// A forward, or a ring relay, whose target DID carries no mark for the month. It never carries
  /// `retry_after_s`: a `fund` of the target ends it (`docs/protocols/pay.md`, "Refusal").
  case paymentRequired = "payment_required"

  /// Temporarily unable; the NACK may say when to retry. Every code this app does not know reads
  /// as this one.
  case unavailable

  /// Whether a NACK with this code may carry `retry_after_s`: only `rateLimited` and
  /// `unavailable` do.
  public var mayCarryRetryAfter: Bool {
    self == .rateLimited || self == .unavailable
  }

  /// The code spelled exactly `wire`, case included. Any other value, nil and blank included,
  /// reads as `unavailable`, as the protocol tells a client to read a code it does not know.
  public static func fromWire(_ wire: String?) -> NackCode {
    wire.flatMap(NackCode.init(rawValue:)) ?? .unavailable
  }
}
