import Foundation
import NyxFoundation

/// The body of a `did-rebind`, a contact to its peer inside their ratchet session: `{"did", "rk"}`
/// with `did` the new mailbox DID and `rk` that DID's whole bundle, the ML-KEM key included, as an
/// invite carries it. A contact with linked devices adds `devices`, the list of them signed under
/// the new DID (navia's `docs/protocol.md`, 7.6). A bundle without the ML-KEM key reads as none, so
/// a rebind never starts a session that is not post-quantum. Members it does not know are ignored.
public struct DidRebindBody: Sendable, Equatable {
  public static let fieldDid = "did"
  public static let fieldRk = "rk"
  public static let fieldDevices = "devices"

  /// The new DID, as the body wrote it: the raw non-empty `did`, whose grammar and uses the
  /// receiver checks.
  public var did: String?

  /// The new DID's bundle; nil when the body has none or one that is not whole.
  public var bundle: PeerBundle?

  /// The signed device list under the new DID; nil when the body carries none.
  public var devices: Data?

  public init(did: String?, bundle: PeerBundle?, devices: Data? = nil) {
    self.did = did
    self.bundle = bundle
    self.devices = devices
  }

  /// The rebind `body` carries, or nil when it is not an object.
  public static func decode(_ body: JSONValue?) -> DidRebindBody? {
    guard let body = body?.objectValue else { return nil }
    return DidRebindBody(
      did: body.optNonEmptyString(fieldDid), bundle: PeerBundle.decode(rk: body[fieldRk]),
      devices: body.optNonEmptyString(fieldDevices).flatMap(Base64Url.decode))
  }

  /// The body of a rebind to `did` with `bundle`, and the list `devices` when there is one.
  public static func encoded(did: String, bundle: PeerBundle, devices: Data? = nil) -> JSONObject {
    var json = JSONObject([fieldDid: .string(did), fieldRk: .object(bundle.encoded())])
    if let devices { json.put(fieldDevices, Base64Url.encode(devices)) }
    return json
  }
}
