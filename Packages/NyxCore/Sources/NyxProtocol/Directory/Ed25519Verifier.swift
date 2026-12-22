import CryptoKit
import Foundation
import NyxFoundation

/// What `SignedDirectoryVerifier` checks a directory signature with. nyx-android's tests stand in
/// for its `Ed25519Verifier` class with a mock; this protocol is where a Swift test stands in.
public protocol Ed25519Verifying: Sendable {
  /// Whether `signatureB64Url` is a valid Ed25519 signature over `message` under the public key
  /// this build associates with `keyId`.
  func verify(keyId: String, message: Data, signatureB64Url: String) -> Bool
}

/// Verifies a directory signature against the trust anchors compiled into this build: the port of
/// nyx-android's `data/directory/Ed25519Verifier.kt`, on CryptoKit's `Curve25519.Signing` where
/// Android runs Tink's pure-Java `Ed25519Verify`. `init(anchors:)` checks against a list of its
/// own instead: a debug build's fixture key (`SignedDirectoryVerifier.fixture`), or a test's.
///
/// Every path answers a boolean rather than throwing: a bad signature is an expected outcome on a
/// hostile network, not an exceptional one, and the caller's job is the same either way, drop the
/// document. Both libraries refuse a signature whose second half is not below the group order, so
/// a valid signature cannot be rewritten into a second one that also verifies.
public struct Ed25519Verifier: Ed25519Verifying {
  static let signatureBytes = 64

  /// The keys a signature is checked against, as `DirectoryTrustAnchors.anchors` lists them.
  private let anchors: [(keyId: String, publicKey: String)]

  /// A verifier over the trust anchors compiled into this build.
  public init() {
    self.init(anchors: DirectoryTrustAnchors.anchors)
  }

  /// A verifier over `anchors` alone.
  init(anchors: [(keyId: String, publicKey: String)]) {
    self.anchors = anchors
  }

  /// False for a `keyId` the anchors do not hold, a signature that is not 64 bytes of base64url,
  /// or a signature that simply does not check out. The three are deliberately indistinguishable
  /// to the caller: all of them mean the document is rejected whole (`docs/protocols/whistles.md`,
  /// "Signed directory").
  ///
  /// The directory emits base64url without padding (RFC 4648 §5). The signature is decoded as the
  /// JDK decodes it (`Base64Url.decodeLeniently`), so a padded or non-canonical spelling of a
  /// valid signature still verifies, as on Android, rather than failing on a formality.
  public func verify(keyId: String, message: Data, signatureB64Url: String) -> Bool {
    guard let publicKey = DirectoryTrustAnchors.publicKey(for: keyId, in: anchors),
      let signature = Base64Url.decodeLeniently(signatureB64Url),
      signature.count == Self.signatureBytes,
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
    else { return false }
    return key.isValidSignature(signature, for: message)
  }
}
