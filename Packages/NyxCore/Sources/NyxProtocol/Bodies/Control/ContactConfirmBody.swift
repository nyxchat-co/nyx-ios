import NyxFoundation

/// The body of a `navia/1.0/contact-confirm` frame (`docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet", "Contact verification"): `{"proof": b64url(HMAC-SHA256(nonce,
/// "nyx-confirm/v1" || pair_fp || scan_did))}`. It goes in an existing direct chat, from the device
/// that displayed an invite code to the device that scanned it, and says that the scan was of a
/// code the sender still held. The proof binds the nonce, the pair of DIDs and the scanner's fresh
/// scan DID, which the inviter reads from the INVITE's proven `from`, so a contact who only learns
/// the nonce cannot verify itself.
///
/// The description names the type only: the proof is a secret-derived tag.
public struct ContactConfirmBody: Sendable, Equatable, CustomStringConvertible {
  private static let fieldProof = "proof"

  /// The 32-byte proof.
  public var proof: [UInt8]

  public init(proof: [UInt8]) {
    self.proof = proof
  }

  public var description: String { "ContactConfirmBody" }

  /// `{"proof": <unpadded base64url>}`.
  public func encoded() -> JSONObject {
    JSONObject([Self.fieldProof: .string(Base64Url.encode(proof))])
  }

  /// The DIDComm document of a `contact-confirm` carrying `proof` from `from` to `to`, under a
  /// fresh id: the frame is a message of its own, so the inbound journal never takes it for a
  /// duplicate of another.
  public static func frameOf(
    proof: [UInt8], from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", DIDCommType.contactConfirm.rawValue)
    json.put("from", from)
    json.put("to", JSONArray([to]))
    json.put("body", ContactConfirmBody(proof: proof).encoded())
    return json.serialized() ?? ""
  }

  /// The proof `body` holds, or nil when it has none in canonical unpadded base64url of exactly
  /// `ContactFingerprint.proofBytes` bytes.
  public static func decode(_ body: JSONValue?) -> ContactConfirmBody? {
    guard let text = body?.objectValue?.opt(fieldProof)?.stringValue,
      let bytes = Base64Url.decode(text, length: ContactFingerprint.proofBytes)
    else { return nil }
    return ContactConfirmBody(proof: Array(bytes))
  }
}
