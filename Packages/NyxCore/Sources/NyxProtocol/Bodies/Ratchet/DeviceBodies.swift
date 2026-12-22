import Foundation
import NyxFoundation

/// What a device parks with a peer for a session to start from (navia's `docs/protocol.md`, 7.6):
/// a one-time X25519 key, the paired ML-KEM-768 encapsulation key and the capability byte, as
/// `{"otk", "kem", "caps"}`. It has no identity key: the signed list of the device pins that. A
/// `PeerBundle` is made of it with `bundle(ik:)`. Its description shows no key.
public struct SpareBundle: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  public let otk: Data
  public let kem: Data
  public let caps: UInt8

  /// - Precondition: `otk` is 32 bytes and `kem` is 1184.
  public init(otk: Data, kem: Data, caps: UInt8) {
    precondition(otk.count == PeerBundle.keyBytes, "A spare holds a 32-byte one-time key")
    precondition(kem.count == PeerBundle.kemBytes, "A spare holds a 1184-byte ML-KEM key")
    self.otk = otk
    self.kem = kem
    self.caps = caps
  }

  /// The spare of a whole bundle: the identity key stays with the list.
  public init(_ bundle: PeerBundle) {
    self.init(otk: bundle.otk, kem: bundle.kem, caps: bundle.caps)
  }

  /// The whole bundle, with the identity key `ik` a signed list pins for the device.
  public func bundle(ik: Data) -> PeerBundle {
    PeerBundle(ik: ik, otk: otk, kem: kem, caps: caps)
  }

  /// `{"otk", "kem", "caps"}`, the body of a `spare` frame.
  public func encoded() -> JSONObject {
    JSONObject([
      PeerBundle.fieldOtk: .string(Base64Url.encode(otk)),
      PeerBundle.fieldKem: .string(Base64Url.encode(kem)),
      PeerBundle.fieldCaps: .integer(Int64(caps)),
    ])
  }

  /// The spare in `object`, or nil when a member is missing or not what it should be (the rules of
  /// `PeerBundle.decode(_:)` without the identity key).
  public static func decode(_ object: JSONObject) -> SpareBundle? {
    guard let otk = PeerBundle.key(object, PeerBundle.fieldOtk, PeerBundle.keyBytes),
      let kem = PeerBundle.key(object, PeerBundle.fieldKem, PeerBundle.kemBytes),
      let caps = PeerBundle.caps(of: object)
    else { return nil }
    return SpareBundle(otk: otk, kem: kem, caps: caps)
  }

  /// The spare a `spare` frame's body holds, or nil when it is not an object or not whole.
  public static func decode(body: JSONValue?) -> SpareBundle? {
    body?.objectValue.flatMap(decode)
  }

  /// The DIDComm document of a `spare` frame from `from` to `to`, under a fresh id.
  public static func frameOf(
    _ spare: SpareBundle, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.spare, body: spare.encoded(), from: from, to: to, id: id)
  }

  public var description: String { "SpareBundle([REDACTED])" }

  public var debugDescription: String { description }
}

/// A signed device list as it travels (navia's `docs/protocol.md`, 7.6): `"NYXD" || 0x01 || u32
/// version || u16 len || root DID || u8 n || n x (u16 len || device DID || ik[32]) || sig[64]`.
/// Navia reads and verifies it; this names the root, which a receiver needs before it can ask Navia
/// to check the signature against the root it pinned.
public enum DeviceListBlob {
  private static let magic = Array("NYXD".utf8) + [0x01]
  private static let rootOffset = 9 + 2

  /// The root DID the list names, or nil when the blob is too short to hold one or is not a list.
  public static func rootDid(of blob: Data) -> String? {
    let bytes = [UInt8](blob)
    guard bytes.starts(with: magic), bytes.count >= rootOffset else { return nil }
    let length = Int(bytes[9]) << 8 | Int(bytes[10])
    guard length > 0, bytes.count >= rootOffset + length else { return nil }
    return String(bytes: bytes[rootOffset..<rootOffset + length], encoding: .utf8)
  }

  /// The device DIDs the list names, read without checking its signature: only for a list that the
  /// main device of this very account sent over a link pair. None when the blob is cut short.
  public static func devices(of blob: Data) -> [String] {
    let bytes = [UInt8](blob)
    guard bytes.starts(with: magic), bytes.count >= rootOffset else { return [] }
    var at = rootOffset + (Int(bytes[9]) << 8 | Int(bytes[10]))
    guard at < bytes.count else { return [] }
    let count = Int(bytes[at])
    at += 1
    var dids: [String] = []
    for _ in 0..<count {
      guard at + 2 <= bytes.count else { return [] }
      let length = Int(bytes[at]) << 8 | Int(bytes[at + 1])
      at += 2
      guard at + length + 32 <= bytes.count,
        let did = String(bytes: bytes[at..<at + length], encoding: .utf8)
      else { return [] }
      dids.append(did)
      at += length + 32
    }
    return dids
  }
}

/// The body of a `devices` frame, from the main device of a peer to each device of ours:
/// `{"list": <b64url blob>, "bundles": [{"owner", "otk", "kem", "caps"}]}`. A bundle is for the
/// receiver to start a session to the device `owner` that the list adds. Members it does not know
/// are ignored.
public struct DevicesBody: Sendable, Equatable {
  public static let fieldList = "list"
  public static let fieldBundles = "bundles"
  public static let fieldOwner = "owner"

  /// A spare bundle and the device DID it belongs to.
  public struct Owned: Sendable, Hashable {
    public let owner: String
    public let spare: SpareBundle

    public init(owner: String, spare: SpareBundle) {
      self.owner = owner
      self.spare = spare
    }
  }

  /// The signed list, as the bytes of its blob.
  public let list: Data
  /// The bundles that were whole; one that is not is left out.
  public let bundles: [Owned]

  public init(list: Data, bundles: [Owned]) {
    self.list = list
    self.bundles = bundles
  }

  public static func decode(_ body: JSONValue?) -> DevicesBody? {
    guard let object = body?.objectValue, let text = object.optNonEmptyString(fieldList),
      let list = Base64Url.decode(text)
    else { return nil }
    var bundles: [Owned] = []
    if let array = object.optJSONArray(fieldBundles) {
      for index in 0..<array.count {
        guard let entry = array.optJSONObject(index),
          let owner = entry.optNonEmptyString(fieldOwner), let spare = SpareBundle.decode(entry)
        else { continue }
        bundles.append(Owned(owner: owner, spare: spare))
      }
    }
    return DevicesBody(list: list, bundles: bundles)
  }

  public func encoded() -> JSONObject {
    var entries = JSONArray()
    for owned in bundles {
      var entry = owned.spare.encoded()
      entry.put(Self.fieldOwner, owned.owner)
      entries.put(.object(entry))
    }
    var body = JSONObject()
    body.put(Self.fieldList, Base64Url.encode(list))
    body.put(Self.fieldBundles, entries)
    return body
  }

  /// The DIDComm document of a `devices` frame from `from` to `to`, under a fresh id.
  public static func frameOf(
    _ body: DevicesBody, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.devices, body: body.encoded(), from: from, to: to, id: id)
  }
}
