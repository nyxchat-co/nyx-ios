import Foundation
import NyxFoundation

/// The Ed25519 public keys this build accepts a signed organisation directory from
/// (`docs/protocols/whistles.md`, "Signed directory"): the port of nyx-android's
/// `data/directory/DirectoryTrustAnchors.kt`, with the same key ids and keys.
///
/// The directory is the list of organisations a source can blow a whistle to, and each entry
/// carries the DID their first message is encrypted for. A forged entry is a forged recipient, so
/// the trust decision cannot live on the mediator: the keys are compiled into the app and a
/// document signed by anything else is rejected whole.
///
/// ### Key lifecycle
///
/// The signing key never exists on the mediator. It is generated offline with `navia-server`'s
/// `sign-directory keygen`, which prints the `key_id` and the base64url public key that belong in
/// `anchors`. `nyx-dir-prod-2026a` signs every document; `nyx-dir-prod-2026b` is a standby whose
/// private half stays offline. One document carries one signature, so a switch away from `a`
/// reaches every shipped version only if `b` is already pinned. `nyx-dir-dev-2026` is for fixtures
/// and the local compose stack and is pinned in debug builds only: a release trusts exactly the two
/// production keys.
///
/// Rotation ships in an app release and nowhere else: there is deliberately no way for the
/// mediator to hand the app a new trust anchor.
public enum DirectoryTrustAnchors {
  /// `key_id` and the raw 32-byte Ed25519 public key, base64url without padding.
  static let anchors: [(keyId: String, publicKey: String)] = {
    var anchors = [
      ("nyx-dir-prod-2026a", "nXSRiP5js1egCNiFIDFIIMSRuUnGsPg7-DPawiONG44"),
      ("nyx-dir-prod-2026b", "QN16uaiCz0-Wr3lzf_sy4dHyl3z5Mgh0RwzYKyDEd_I"),
    ]
    #if DEBUG
      anchors += fixtureAnchors
    #endif
    return anchors
  }()

  #if DEBUG
    /// Debug builds only: the development key the shared directory fixture
    /// (`Tests/Fixtures/directory_fixture.json`) is signed with. `SignedDirectoryVerifier.fixture`
    /// trusts it alone, for the UI tests' seeded directory (`UITestLaunch` in NyxAppCore). A
    /// release build compiles none of it.
    static let fixtureAnchors: [(keyId: String, publicKey: String)] = [
      ("nyx-dir-dev-2026", "NoRE4gLhpxT-jyv94UwmPxrYQ38aRFkZcRVzJ66Z6Gs")
    ]
  #endif

  /// The raw 32-byte public key for `keyId`, or nil when this build does not trust that key.
  ///
  /// The key id must match code unit for code unit, as Kotlin's map lookup matches a `String`, not
  /// by Swift's canonical equivalence.
  public static func publicKey(for keyId: String) -> Data? {
    publicKey(for: keyId, in: anchors)
  }

  /// Every `key_id` this build trusts, in the order they are listed.
  public static func knownKeyIds() -> [String] {
    anchors.map(\.keyId)
  }

  /// `publicKey(for:)` over `anchors`: nil for an unknown key id, and for a constant that does not
  /// decode to 32 bytes, a build-time mistake rather than something a document can trigger.
  static func publicKey(
    for keyId: String, in anchors: [(keyId: String, publicKey: String)]
  ) -> Data? {
    guard let encoded = anchors.first(where: { JavaText.equals($0.keyId, keyId) })?.publicKey,
      let key = Base64Url.decodeLeniently(encoded), key.count == ed25519PublicKeyBytes
    else { return nil }
    return key
  }

  static let ed25519PublicKeyBytes = 32
}
