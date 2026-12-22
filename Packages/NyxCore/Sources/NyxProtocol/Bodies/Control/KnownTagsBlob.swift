import CryptoKit
import Foundation
import NyxFoundation

/// The sealed set of recognition tags a QR or link invite publishes at the mediator beside its
/// ML-KEM key (`docs/protocols/whistles.md`, "Contact verification"): an open slot of `slot/1`
/// that anyone may read and nobody can take. nyx-android's `KnownTagsBlob`.
///
/// - `k = SHA-256("nyx-known/3 locate" || 0x00 || code_did || 0x00 || nonce)`, UTF-8.
/// - `id = HMAC-SHA256(k, "id")[0..16]` is the slot id and `key = HMAC-SHA256(k, "key")` the AES-256
///   key. The nonce is 128 random bits, so no memory-hard hash is needed: the mediator cannot
///   guess a code it never saw.
/// - The blob is `n12 || AES-256-GCM(set) || tag16` with `aad = id`, in unpadded base64url:
///   `KnownTags.byteCount + 28` bytes, 4134 characters, the size of a word-code slot.
///
/// A holder of the code opens it, and so does anyone who read the code; what it reveals is
/// whether the reader holds one of the owner's chats, to the reader alone.
public enum KnownTagsBlob {
  /// What a code names at the mediator: the slot id, as `slot/1` writes it, and the key.
  public struct Locator: Sendable, CustomStringConvertible {
    public let id: String
    fileprivate let idBytes: Data
    fileprivate let key: SymmetricKey

    public var description: String { "KnownTagsBlob.Locator" }
  }

  private static let locateContext = "nyx-known/3 locate"
  private static let nonceBytes = 12
  private static let tagBytes = 16
  private static let idBytes = 16

  public static func locate(codeDid: String, nonce: String) -> Locator {
    var input = Data(locateContext.utf8)
    input.append(0)
    input.append(Data(codeDid.utf8))
    input.append(0)
    input.append(Data(nonce.utf8))
    let k = SymmetricKey(data: Data(SHA256.hash(data: input)))
    let id = Data(HMAC<SHA256>.authenticationCode(for: Data("id".utf8), using: k)).prefix(idBytes)
    let key = Data(HMAC<SHA256>.authenticationCode(for: Data("key".utf8), using: k))
    return Locator(id: Base64Url.encode(id), idBytes: id, key: SymmetricKey(data: key))
  }

  /// The blob of `set`, `KnownTags.byteCount` bytes, sealed under `locator`.
  public static func seal(_ set: [UInt8], under locator: Locator) throws -> String {
    let nonce = AES.GCM.Nonce()
    let sealed = try AES.GCM.seal(
      Data(set), using: locator.key, nonce: nonce, authenticating: locator.idBytes)
    return Base64Url.encode(Data(nonce) + sealed.ciphertext + sealed.tag)
  }

  /// The set `blob` holds, or nil when it is not a blob of the right size that opens under
  /// `locator`.
  public static func open(_ blob: String, under locator: Locator) -> KnownTags? {
    let size = nonceBytes + KnownTags.byteCount + tagBytes
    guard let bytes = Base64Url.decode(blob, length: size) else { return nil }
    guard let nonce = try? AES.GCM.Nonce(data: bytes.prefix(nonceBytes)),
      let box = try? AES.GCM.SealedBox(
        nonce: nonce, ciphertext: bytes.dropFirst(nonceBytes).dropLast(tagBytes),
        tag: bytes.suffix(tagBytes)),
      let plain = try? AES.GCM.open(box, using: locator.key, authenticating: locator.idBytes)
    else { return nil }
    return KnownTags(bytes: Array(plain))
  }
}
