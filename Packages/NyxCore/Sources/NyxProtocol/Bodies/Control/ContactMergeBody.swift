import NyxFoundation

/// The body of a `navia/1.0/contact-merge` frame (`docs/protocols/whistles.md`, "Messages, receipts
/// and the ratchet", "Contact verification"): `{"did_new_self", "did_new_peer", "proof"}`. It goes in
/// the old chat of a contact whose new chat turned out to be with the same person, and asks the
/// other end to fold the new chat into the old one. `didNewSelf` is the sender's DID in the new
/// chat and `didNewPeer` the receiver's. The proof is
/// `ContactFingerprint.mergeProof` under the old chat's pair secret.
///
/// The description names the type only.
public struct ContactMergeBody: Sendable, Equatable, CustomStringConvertible {
  private static let fieldSelf = "did_new_self"
  private static let fieldPeer = "did_new_peer"
  private static let fieldProof = "proof"

  public var didNewSelf: String
  public var didNewPeer: String
  public var proof: [UInt8]

  public init(didNewSelf: String, didNewPeer: String, proof: [UInt8]) {
    self.didNewSelf = didNewSelf
    self.didNewPeer = didNewPeer
    self.proof = proof
  }

  public var description: String { "ContactMergeBody" }

  public func encoded() -> JSONObject {
    JSONObject([
      Self.fieldSelf: .string(didNewSelf), Self.fieldPeer: .string(didNewPeer),
      Self.fieldProof: .string(Base64Url.encode(proof)),
    ])
  }

  /// The DIDComm document of a `contact-merge` from `from` to `to`, the old chat's two DIDs, under
  /// a fresh id.
  public static func frameOf(
    _ body: ContactMergeBody, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", DIDCommType.contactMerge.rawValue)
    json.put("from", from)
    json.put("to", JSONArray([to]))
    json.put("body", body.encoded())
    return json.serialized() ?? ""
  }

  /// What `body` holds, or nil when a DID is missing or blank, or the proof is not canonical
  /// unpadded base64url of exactly `ContactFingerprint.proofBytes` bytes.
  public static func decode(_ body: JSONValue?) -> ContactMergeBody? {
    guard let members = body?.objectValue, let didSelf = members.opt(fieldSelf)?.stringValue,
      let didPeer = members.opt(fieldPeer)?.stringValue, !AndroidText.isBlank(didSelf),
      !AndroidText.isBlank(didPeer), let text = members.opt(fieldProof)?.stringValue,
      let proof = Base64Url.decode(text, length: ContactFingerprint.proofBytes)
    else { return nil }
    return ContactMergeBody(didNewSelf: didSelf, didNewPeer: didPeer, proof: Array(proof))
  }
}
