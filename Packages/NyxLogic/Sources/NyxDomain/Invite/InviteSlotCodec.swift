import CryptoKit
import Foundation
import NyxFoundation
import NyxProtocol

/// A sealed code: its 10 bytes, the slot id to put it under and the blob to put.
public struct SealedCode: Sendable, CustomStringConvertible {
  public let code: Data
  public let id: String
  public let blob: String
  public var description: String { "SealedCode" }
}

/// What a code names at the mediator: the 16-byte slot id and the key that opens the blob.
public struct SlotKeys: Sendable, CustomStringConvertible {
  public let idBytes: Data
  public private(set) var key: Data
  public var id: String { Base64Url.encode(idBytes) }
  public var description: String { "SlotKeys" }

  init(idBytes: Data, key: Data) {
    self.idBytes = idBytes
    self.key = key
  }

  public mutating func wipe() {
    key.wipeBytes()
  }
}

/// The invite a one-time code carries: the QR payload without a name, and with the ML-KEM key
/// itself.
public struct InviteCodePayload: Sendable, CustomStringConvertible {
  public let did: String
  public let nonce: String
  public let keys: InviteKeys
  public let kem: Data
  public var description: String { "InviteCodePayload" }

  /// The JSON of a code's invite: `{did, nonce, rk: {ik, otk, caps, kh}, kem, s}`, `s` being 16
  /// random bytes that make equal invites differ.
  public static func encode(did: String, nonce: String, bundle: PeerBundle, salt: Data) -> Data? {
    let object = JSONObject([
      "did": .string(did), "nonce": .string(nonce),
      "rk": .object(bundle.inviteKeys().encoded()),
      "kem": .string(Base64Url.encode(bundle.kem)), "s": .string(Base64Url.encode(salt)),
    ])
    return object.serialized()?.data(using: .utf8)
  }

  /// Reads an opened payload strictly: a DID, a nonce, keys, a 1184-byte ML-KEM key that hashes
  /// to the keys' `kh`, and no name. Nil for anything else.
  public static func parse(_ bytes: Data) -> InviteCodePayload? {
    guard let text = String(data: bytes, encoding: .utf8), let json = try? JSONObject(parsing: text)
    else { return nil }
    let did = json.optString("did")
    guard did.hasPrefix(AppConstants.Invite.didPeerPrefix),
      did.count > AppConstants.Invite.didPeerPrefix.count
    else { return nil }
    let nonce = json.optString("nonce")
    guard nonce.count == AppConstants.Invite.nonceHexLength,
      nonce.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }),
      !json.has("name"), let keys = InviteKeys.decode(json.optJSONObject("rk")),
      case .string(let kemText)? = json.opt("kem"),
      let kem = Base64Url.decode(kemText, length: PeerBundle.kemBytes),
      keys.bundle(with: kem) != nil
    else { return nil }
    return InviteCodePayload(did: did, nonce: nonce, keys: keys, kem: kem)
  }
}

/// The sealing of a one-time word code (`docs/protocols/word-codes.md`): nyx-android's
/// `InviteSlotCodec`. The invite's payload is padded to 3072 bytes and committed to by an Argon2id
/// hash whose first 10 bytes are the code; a second Argon2id of the code gives the slot id the
/// mediator knows it by and the key that seals the blob. The two runs of a call are sequential,
/// 64 MiB each, through `Argon2Kdf` (Navia's, off the main actor).
public struct InviteSlotCodec: Sendable {
  public static let codeBytes = 10
  public static let plainBytes = 3072
  /// The longest payload: the 2-byte length takes the rest of `plainBytes`.
  public static let maxPayload = plainBytes - 2

  private static let nonceBytes = 12
  private static let idBytes = 16
  private static let params = Argon2Params(memoryKib: 65536, iterations: 3, parallelism: 1)
  private static let commitLabel = Data("nyx-code/1 commit".utf8)
  private static let commitSalt = Array("nyx-code/1/commit".utf8)
  private static let locateSalt = Array("nyx-code/1/locate".utf8)

  private let argon2: any Argon2Kdf

  public init(argon2: any Argon2Kdf) {
    self.argon2 = argon2
  }

  /// Seals `payload` under a fresh nonce; nil when it is over `maxPayload` bytes, which no code
  /// can carry.
  public func seal(_ payload: Data, nonce: Data? = nil) async throws -> SealedCode? {
    guard payload.count <= Self.maxPayload else { return nil }
    let nonce = nonce ?? Data((0..<Self.nonceBytes).map { _ in UInt8.random(in: .min ... .max) })
    var plain = Data(count: Self.plainBytes)
    plain[0] = UInt8(payload.count >> 8)
    plain[1] = UInt8(payload.count & 0xff)
    plain.replaceSubrange(2..<2 + payload.count, with: payload)
    defer { plain.wipeBytes() }
    let code = try await commit(plain)
    var keys = try await locate(code)
    defer { keys.wipe() }
    let sealed = try AES.GCM.seal(
      plain, using: SymmetricKey(data: keys.key), nonce: AES.GCM.Nonce(data: nonce),
      authenticating: keys.idBytes)
    return SealedCode(
      code: code, id: keys.id, blob: Base64Url.encode(nonce + sealed.ciphertext + sealed.tag))
  }

  /// What `code` names at the mediator.
  public func locate(_ code: Data) async throws -> SlotKeys {
    var prk = try await derive(code, salt: Self.locateSalt)
    defer { prk.wipeBytes() }
    return SlotKeys(
      idBytes: Self.hmac(prk, "id").prefix(Self.idBytes).asData, key: Self.hmac(prk, "key"))
  }

  /// The payload `blob` holds, or nil when it does not open under `keys` or does not commit to
  /// `code`. The commitment is checked before any byte of the payload is used.
  public func open(code: Data, keys: SlotKeys, blob: String) async throws -> Data? {
    let blobBytes = Self.nonceBytes + Self.plainBytes + 16
    guard let bytes = Base64Url.decode(blob, length: blobBytes) else { return nil }
    var plain: Data
    do {
      let box = try AES.GCM.SealedBox(
        nonce: AES.GCM.Nonce(data: bytes.prefix(Self.nonceBytes)),
        ciphertext: bytes.dropFirst(Self.nonceBytes).dropLast(16), tag: bytes.suffix(16))
      plain = try AES.GCM.open(
        box, using: SymmetricKey(data: keys.key), authenticating: keys.idBytes)
    } catch {
      return nil
    }
    defer { plain.wipeBytes() }
    let length = Int(plain[plain.startIndex]) << 8 | Int(plain[plain.startIndex + 1])
    guard plain.count == Self.plainBytes, length <= Self.maxPayload else { return nil }
    var committed = try await commit(plain)
    defer { committed.wipeBytes() }
    guard Self.constantTimeEqual(committed, code) else { return nil }
    return Data(plain[plain.startIndex + 2..<plain.startIndex + 2 + length])
  }

  private func commit(_ plain: Data) async throws -> Data {
    var pass = Data(SHA256.hash(data: Self.commitLabel + plain))
    defer { pass.wipeBytes() }
    var derived = try await derive(pass, salt: Self.commitSalt)
    defer { derived.wipeBytes() }
    return derived.prefix(Self.codeBytes).asData
  }

  private func derive(_ secret: Data, salt: [UInt8]) async throws -> Data {
    let input = SecretBytes(copying: secret)
    defer { input.wipe() }
    let out = try await argon2.derive(secret: input, salt: salt, params: Self.params)
    defer { out.wipe() }
    return out.withUnsafeBytes { Data($0) }
  }

  private static func constantTimeEqual(_ left: Data, _ right: Data) -> Bool {
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for (a, b) in zip(left, right) { difference |= a ^ b }
    return difference == 0
  }

  private static func hmac(_ key: Data, _ label: String) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8), using: SymmetricKey(data: key)))
  }
}

extension Sequence where Element == UInt8 {
  fileprivate var asData: Data { Data(self) }
}
