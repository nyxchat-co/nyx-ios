import CryptoKit
import Foundation
import NyxFoundation

/// What a group call's `secret` derives (`docs/protocols/group-calls.md`, "Keys from the secret"):
/// HKDF-SHA256 with an empty salt, one `info` string per output. The secret travels in the
/// `gcall-start` frame inside the group's ratchet sessions, so only members hold it.
public struct GroupCallSecret: Sendable, Hashable, CustomStringConvertible {
  public static let byteCount = 32

  private static let joinInfo = "navia/gcall-join/1"
  private static let roomInfo = "navia/gcall-room/1"
  private static let pidInfo = "navia/gcall-pid/1"
  private static let saltInfo = "navia/gcall-salt/1"
  static let dcInfo = "navia/gcall-dc/1"
  private static let verifierPrefix = "navia/gcall-verifier/1"

  private let bytes: Data

  public init?(bytes: Data) {
    guard bytes.count == Self.byteCount else { return nil }
    self.bytes = bytes
  }

  /// The secret of unpadded base64url `text`, or nil when it is not 32 bytes.
  public init?(encoded text: String) {
    guard let bytes = Base64Url.decode(text, length: Self.byteCount) else { return nil }
    self.bytes = bytes
  }

  private init(validated bytes: Data) {
    self.bytes = bytes
  }

  /// A fresh secret from the system's random source.
  public static func random() -> GroupCallSecret {
    GroupCallSecret(validated: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
  }

  public var encoded: String { Base64Url.encode(bytes) }

  /// Never the bytes.
  public var description: String { "GroupCallSecret" }

  private func derive(_ info: String, count: Int = 32) -> Data {
    let key = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: bytes), salt: Data(), info: Data(info.utf8),
      outputByteCount: count)
    return key.withUnsafeBytes { Data($0) }
  }

  /// The token that proves knowledge of the secret to `POST /gcall/join`.
  public var joinToken: Data { derive(Self.joinInfo) }

  /// The room's name on the mediator and the SFU: 32 hex characters.
  public var room: String { Self.hex(derive(Self.roomInfo, count: 16)) }

  /// The key that tags participant ids, so a member maps a pid to a roster DID and the SFU cannot.
  public var pidKey: Data { derive(Self.pidInfo) }

  /// The salt of the frame key ratchet.
  public var ratchetSalt: Data { derive(Self.saltInfo) }

  /// The key of the outer layer of every data-channel packet (`GroupCallPacket`).
  public var dcKey: Data { derive(Self.dcInfo) }

  /// `base64url(SHA-256("navia/gcall-verifier/1" || join_token))`: what `gcall-open` stores, so the
  /// mediator can check a join token and never learns the secret.
  public var roomAuth: String {
    Base64Url.encode(Data(SHA256.hash(data: Data(Self.verifierPrefix.utf8) + joinToken)))
  }

  /// The join token as the join request carries it.
  public var joinAuth: String { Base64Url.encode(joinToken) }

  static func hex(_ bytes: some DataProtocol) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }
}

/// A participant's id in a room: `hex(nonce || tag)`, 8 random bytes of nonce per join and
/// `tag = HMAC-SHA256(pid_key, nonce || group DID)[..8]`. A member recomputes the tag for each DID
/// of the roster and so maps a pid to a member; the SFU, which lacks `pid_key`, cannot, and a new
/// nonce at every join links no two joins.
public enum GroupCallPid {
  public static let nonceBytes = 8
  public static let tagBytes = 8
  public static let hexLength = (nonceBytes + tagBytes) * 2

  /// A fresh pid for `groupDid` under `secret`.
  public static func make(secret: GroupCallSecret, groupDid: String) -> String {
    let nonce = Data(SymmetricKey(size: .bits128).withUnsafeBytes { Data($0.prefix(nonceBytes)) })
    return make(secret: secret, groupDid: groupDid, nonce: nonce)
  }

  static func make(secret: GroupCallSecret, groupDid: String, nonce: Data) -> String {
    GroupCallSecret.hex(nonce + tag(secret: secret, groupDid: groupDid, nonce: nonce))
  }

  /// The roster DID `pid` belongs to, or nil when no DID of `roster` tags it. Compared in constant
  /// time over the whole roster.
  public static func member(of pid: String, secret: GroupCallSecret, roster: [String]) -> String? {
    guard pid.utf8.count == hexLength, let raw = decodeHex(pid) else { return nil }
    let nonce = raw.prefix(nonceBytes)
    let given = raw.suffix(tagBytes)
    var found: String?
    for did in roster {
      let expected = tag(secret: secret, groupDid: did, nonce: Data(nonce))
      if constantTimeEquals(Data(given), expected) { found = found ?? did }
    }
    return found
  }

  private static func tag(secret: GroupCallSecret, groupDid: String, nonce: Data) -> Data {
    let mac = HMAC<SHA256>.authenticationCode(
      for: nonce + Data(groupDid.utf8), using: SymmetricKey(data: secret.pidKey))
    return Data(Data(mac).prefix(tagBytes))
  }

  private static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for (x, y) in zip(a, b) { difference |= x ^ y }
    return difference == 0
  }

  private static func decodeHex(_ text: String) -> Data? {
    var out = Data()
    var iterator = text.utf8.makeIterator()
    func nibble(_ c: UInt8) -> UInt8? {
      switch c {
      case 48...57: c - 48
      case 97...102: c - 87
      default: nil
      }
    }
    while let high = iterator.next(), let low = iterator.next() {
      guard let h = nibble(high), let l = nibble(low) else { return nil }
      out.append(h << 4 | l)
    }
    return out
  }
}
