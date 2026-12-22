import CryptoKit
import Foundation
import NyxFoundation

/// What a peer publishes for a first session (navia's `docs/protocol.md`): the identity key of
/// the account behind one of its DIDs, a fresh one-time X25519 key (32 bytes each), the paired
/// one-time ML-KEM-768 encapsulation key (1184 bytes) and the capability byte it was published
/// with: nyx-android's `domain/model/PeerBundle.kt`. The one-time keys are used once: the party
/// that made them deletes them when the inbound session is created.
///
/// It travels with the DID it belongs to: in a group invite, a whistle accept, a thread rebind or
/// an `init` frame, as the `rk` object `encoded()` writes. A QR code or link carries `InviteKeys`
/// instead, and the ML-KEM key comes from the mediator. It never reaches the mediator in the clear
/// except as that one public ML-KEM key. Its description shows no key.
///
/// There is no bundle without a `kem`: `decode(rk:)` refuses one, so no session can start
/// classically.
public struct PeerBundle: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  /// The length of each X25519 key.
  public static let keyBytes = 32

  /// The length of the ML-KEM-768 encapsulation key.
  public static let kemBytes = 1184

  public static let fieldIk = "ik"
  public static let fieldOtk = "otk"
  public static let fieldKem = "kem"
  public static let fieldCaps = "caps"

  public let ik: Data
  public let otk: Data
  public let kem: Data
  public let caps: UInt8

  /// - Precondition: `ik` and `otk` are 32 bytes and `kem` is 1184.
  public init(ik: Data, otk: Data, kem: Data, caps: UInt8) {
    precondition(
      ik.count == Self.keyBytes && otk.count == Self.keyBytes,
      "A bundle holds two \(Self.keyBytes)-byte keys")
    precondition(kem.count == Self.kemBytes, "A bundle holds a \(Self.kemBytes)-byte ML-KEM key")
    self.ik = ik
    self.otk = otk
    self.kem = kem
    self.caps = caps
  }

  /// The `rk` object of every body that carries a whole bundle.
  public func encoded() -> JSONObject {
    JSONObject([
      Self.fieldIk: .string(Base64Url.encode(ik)),
      Self.fieldOtk: .string(Base64Url.encode(otk)),
      Self.fieldKem: .string(Base64Url.encode(kem)),
      Self.fieldCaps: .integer(Int64(caps)),
    ])
  }

  /// What a QR code or link carries of this bundle: the keys but for `kem`, whose fingerprint
  /// stands in.
  public func inviteKeys() -> InviteKeys {
    InviteKeys(ik: ik, otk: otk, caps: caps, kh: Self.kemHash(kem))
  }

  /// The bundle in the `rk` member of a body, or nil when there is none, it lacks `kem` (a
  /// version-1 bundle), or a member is not what it should be: three canonical unpadded base64url
  /// keys of 32, 32 and 1184 bytes and an integer `caps` from 0 to 255.
  public static func decode(rk: JSONValue?) -> PeerBundle? {
    guard let object = rk?.objectValue else { return nil }
    return decode(object)
  }

  /// `decode(rk:)` for the object itself, which an `init` frame's body is.
  public static func decode(_ object: JSONObject) -> PeerBundle? {
    guard let ik = key(object, fieldIk, keyBytes), let otk = key(object, fieldOtk, keyBytes),
      let kem = key(object, fieldKem, kemBytes), let caps = caps(of: object)
    else { return nil }
    return PeerBundle(ik: ik, otk: otk, kem: kem, caps: caps)
  }

  /// `caps` as a JSON integer from 0 to 255, or nil for anything else: a string, a fraction (`1.0`
  /// included), a boolean, a number out of range. `InviteKeys.decode(code:)` reads a code's text
  /// strictly, so `0x10` and `010` never get here as integers; a body arrives from serde_json,
  /// which writes plain decimals only.
  static func caps(of object: JSONObject) -> UInt8? {
    guard case .integer(let value)? = object.opt(fieldCaps), (0...255).contains(value) else {
      return nil
    }
    return UInt8(value)
  }

  /// One member as exactly `length` bytes of canonical unpadded base64url, or nil.
  static func key(_ object: JSONObject, _ name: String, _ length: Int) -> Data? {
    guard case .string(let text)? = object.opt(name) else { return nil }
    return Base64Url.decode(text, length: length)
  }

  /// SHA-256 of the raw 1184 bytes of an ML-KEM key: the `kh` of a code.
  public static func kemHash(_ kem: Data) -> Data {
    Data(SHA256.hash(data: kem))
  }

  public var description: String { "PeerBundle([REDACTED])" }

  public var debugDescription: String { description }
}

/// What a QR code or invite link holds of the inviter's bundle: `{ik, otk, caps, kh}`. The ML-KEM
/// key is too long for a code, so the scanner fetches it from the mediator and `bundle(with:)`
/// accepts it only when its SHA-256 is `kh`. Its description shows no key.
public struct InviteKeys: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let fieldKh = "kh"

  public let ik: Data
  public let otk: Data
  public let caps: UInt8
  public let kh: Data

  /// - Precondition: all three byte strings are 32 bytes.
  public init(ik: Data, otk: Data, caps: UInt8, kh: Data) {
    precondition(
      ik.count == PeerBundle.keyBytes && otk.count == PeerBundle.keyBytes
        && kh.count == PeerBundle.keyBytes,
      "Invite keys are \(PeerBundle.keyBytes) bytes each")
    self.ik = ik
    self.otk = otk
    self.caps = caps
    self.kh = kh
  }

  /// The `rk` object of a QR code or link.
  public func encoded() -> JSONObject {
    JSONObject([
      PeerBundle.fieldIk: .string(Base64Url.encode(ik)),
      PeerBundle.fieldOtk: .string(Base64Url.encode(otk)),
      PeerBundle.fieldCaps: .integer(Int64(caps)),
      Self.fieldKh: .string(Base64Url.encode(kh)),
    ])
  }

  /// The whole bundle when `kem` is the key `kh` names, else nil. The hash is checked here and
  /// nowhere else, so no path to a session skips it.
  public func bundle(with kem: Data?) -> PeerBundle? {
    guard let kem, kem.count == PeerBundle.kemBytes, PeerBundle.kemHash(kem) == kh else {
      return nil
    }
    return PeerBundle(ik: ik, otk: otk, kem: kem, caps: caps)
  }

  /// The keys an `rk` object of a code holds, or nil for anything else, a full bundle included.
  /// A code never carries the key itself, so an object with both `kem` and `kh` is refused.
  public static func decode(_ object: JSONObject?) -> InviteKeys? {
    guard let object, !object.has(PeerBundle.fieldKem),
      let ik = PeerBundle.key(object, PeerBundle.fieldIk, PeerBundle.keyBytes),
      let otk = PeerBundle.key(object, PeerBundle.fieldOtk, PeerBundle.keyBytes),
      let kh = PeerBundle.key(object, fieldKh, PeerBundle.keyBytes),
      let caps = PeerBundle.caps(of: object)
    else { return nil }
    return InviteKeys(ik: ik, otk: otk, caps: caps, kh: kh)
  }

  /// The keys the `rk` of a scanned code's text holds. The text is read strictly (RFC 8259), so
  /// that a `caps` written as `0x10` or `010`, which org.json's reader takes for 16 and 8, is
  /// refused as it is by the peers that read a code with a strict parser.
  public static func decode(code: String) -> InviteKeys? {
    guard let value = try? JSONValue.parseStrict(code), case .object(let object) = value else {
      return nil
    }
    return decode(object.optJSONObject("rk"))
  }

  public var description: String { "InviteKeys([REDACTED])" }

  public var debugDescription: String { description }
}
