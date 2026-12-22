import CryptoKit
import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// `Ed25519Verifier` and `DirectoryTrustAnchors`: the port of nyx-android's `Ed25519VerifierTest`,
/// case for case, then what the Swift port keeps on its own.
///
/// These are the tests that would catch a trust anchor being mistyped, dropped, or quietly
/// widened. The signature cases use the shared fixture, so a CryptoKit change in verification
/// behaviour would fail here rather than in production.
struct Ed25519VerifierTests {
  let verifier = Ed25519Verifier()

  @Test("should verify the fixture directory signature")
  func verifiesTheDirectory() throws {
    // Given the canonical bytes the signer signed
    let message = Data(try DirectoryFixture.directoryCanonical().utf8)

    #expect(
      verifier.verify(
        keyId: try DirectoryFixture.keyId(), message: message,
        signatureB64Url: try DirectoryFixture.directorySignature()))
  }

  @Test("should verify the fixture single-entry signature")
  func verifiesTheEntry() throws {
    let message = Data(try DirectoryFixture.entryCanonical().utf8)

    #expect(
      verifier.verify(
        keyId: try DirectoryFixture.keyId(), message: message,
        signatureB64Url: try DirectoryFixture.entrySignature()))
  }

  @Test("should reject a message with a single flipped byte")
  func rejectsAFlippedMessageByte() throws {
    // Given the canonical bytes with one bit changed somewhere in the middle
    var message = Data(try DirectoryFixture.directoryCanonical().utf8)
    message[message.count / 2] ^= 0x01

    #expect(
      !verifier.verify(
        keyId: try DirectoryFixture.keyId(), message: message,
        signatureB64Url: try DirectoryFixture.directorySignature()))
  }

  @Test("should reject a signature with a single flipped byte")
  func rejectsAFlippedSignatureByte() throws {
    // Given a signature that decodes to 64 bytes but is not the right 64 bytes
    var raw = try #require(Base64Url.decode(try DirectoryFixture.directorySignature()))
    raw[0] ^= 0x01
    let tampered = Base64Url.encode(raw)

    #expect(
      !verifier.verify(
        keyId: try DirectoryFixture.keyId(),
        message: Data(try DirectoryFixture.directoryCanonical().utf8), signatureB64Url: tampered))
  }

  @Test("should reject an unknown key id even when the signature itself is valid")
  func rejectsAnUnknownKeyId() throws {
    // Given a key id this build ships no anchor for
    let message = Data(try DirectoryFixture.directoryCanonical().utf8)

    // Then a mediator cannot introduce its own signing key by naming it
    #expect(
      !verifier.verify(
        keyId: "nyx-dir-attacker-2026", message: message,
        signatureB64Url: try DirectoryFixture.directorySignature()))
  }

  @Test("should reject a signature that is not valid base64url")
  func rejectsInvalidBase64Url() throws {
    let message = Data(try DirectoryFixture.directoryCanonical().utf8)

    #expect(
      !verifier.verify(
        keyId: try DirectoryFixture.keyId(), message: message, signatureB64Url: "not base64url!!"))
  }

  @Test("should reject a signature of the wrong length")
  func rejectsTheWrongLength() throws {
    // Given valid base64url that decodes to something other than 64 bytes
    let short = Base64Url.encode(Data(count: 32))

    #expect(
      !verifier.verify(
        keyId: try DirectoryFixture.keyId(),
        message: Data(try DirectoryFixture.directoryCanonical().utf8), signatureB64Url: short))
  }

  // MARK: - Trust anchors

  @Test("should hold the development key the fixture was signed with")
  func holdsTheDevelopmentKey() throws {
    let key = try #require(DirectoryTrustAnchors.publicKey(for: try DirectoryFixture.keyId()))

    // Then the compiled-in anchor is byte-identical to the fixture's public key
    #expect(key == Base64Url.decodeLeniently(try DirectoryFixture.publicKeyB64Url()))
    #expect(key.count == 32)
  }

  @Test("should hold no anchor for an unknown key id")
  func holdsNoUnknownAnchor() {
    #expect(DirectoryTrustAnchors.publicKey(for: "nyx-dir-attacker-2026") == nil)
  }

  @Test("should expose every anchor as a decodable 32-byte key")
  func exposesDecodableAnchors() {
    // A mistyped constant would otherwise only surface as a live directory that silently stops
    // verifying
    for keyId in DirectoryTrustAnchors.knownKeyIds() {
      let key = DirectoryTrustAnchors.publicKey(for: keyId)
      #expect(key?.count == 32, "Anchor \(keyId) does not decode to a key")
    }
  }

  // MARK: - What the Swift port keeps on its own

  @Test("trusts the two production keys, and the development key in a debug build only")
  func shipsTheProductionAnchors() {
    // The public halves in the server deployment config's directory/anchors.tsv
    let production: [(keyId: String, publicKey: String)] = [
      ("nyx-dir-prod-2026a", "nXSRiP5js1egCNiFIDFIIMSRuUnGsPg7-DPawiONG44"),
      ("nyx-dir-prod-2026b", "QN16uaiCz0-Wr3lzf_sy4dHyl3z5Mgh0RwzYKyDEd_I"),
    ]
    var expectedIds = production.map(\.keyId)
    #if DEBUG
      expectedIds.append("nyx-dir-dev-2026")
    #endif

    #expect(DirectoryTrustAnchors.knownKeyIds() == expectedIds)
    for anchor in production {
      #expect(
        DirectoryTrustAnchors.publicKey(for: anchor.keyId) == Base64Url.decode(anchor.publicKey))
    }
  }

  @Test("matches a key id by its code units, not by canonical equivalence")
  func matchesKeyIdsByCodeUnits() {
    // The Kelvin sign U+212A is canonically equivalent to "K"; Kotlin's map holds them apart
    let key = "NoRE4gLhpxT-jyv94UwmPxrYQ38aRFkZcRVzJ66Z6Gs"
    let anchors = [(keyId: "\u{212A}ey", publicKey: key)]

    #expect(DirectoryTrustAnchors.publicKey(for: "\u{212A}ey", in: anchors) != nil)
    #expect(DirectoryTrustAnchors.publicKey(for: "Key", in: anchors) == nil)
  }

  @Test("holds no key for a constant that is not 32 bytes of base64url")
  func refusesMalformedConstants() {
    let anchors = [
      (keyId: "short", publicKey: Base64Url.encode(Data(count: 31))),
      (keyId: "broken", publicKey: "not base64url!!"),
    ]

    #expect(DirectoryTrustAnchors.publicKey(for: "short", in: anchors) == nil)
    #expect(DirectoryTrustAnchors.publicKey(for: "broken", in: anchors) == nil)
  }

  @Test("verifies a padded or non-canonical spelling of the signature, as the JDK decoder reads it")
  func takesTheJDKSpellings() throws {
    let keyId = try DirectoryFixture.keyId()
    let message = Data(try DirectoryFixture.directoryCanonical().utf8)
    let signature = try DirectoryFixture.directorySignature()
    // The 86th character of a 64-byte signature carries 2 bits and 4 unused ones: the same
    // character with its lowest bit set spells the same last byte
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
    let last = try #require(signature.last.flatMap { alphabet.firstIndex(of: $0) })
    #expect(last & 0b1111 == 0)
    let nonCanonical = String(signature.dropLast()) + String(alphabet[last | 1])

    #expect(verifier.verify(keyId: keyId, message: message, signatureB64Url: signature + "=="))
    #expect(verifier.verify(keyId: keyId, message: message, signatureB64Url: nonCanonical))
    #expect(!verifier.verify(keyId: keyId, message: message, signatureB64Url: signature + "="))
  }

  @Test("rejects the fixture signature with S + L in its second half, as Tink does")
  func rejectsAnUnreducedScalar() throws {
    // Tink's Ed25519.verify refuses an S that is not below the group order L; without that check
    // S + L would be a second valid signature of the same message
    // L = 2^252 + 27742317777372353535851937790883648493, little-endian
    let order: [UInt8] = [
      0xED, 0xD3, 0xF5, 0x5C, 0x1A, 0x63, 0x12, 0x58,
      0xD6, 0x9C, 0xF7, 0xA2, 0xDE, 0xF9, 0xDE, 0x14,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
    ]
    var signature = Array(try #require(Base64Url.decode(try DirectoryFixture.directorySignature())))
    var carry = 0
    for index in 0..<32 {
      let sum = Int(signature[32 + index]) + Int(order[index]) + carry
      signature[32 + index] = UInt8(truncatingIfNeeded: sum)
      carry = sum >> 8
    }
    #expect(carry == 0)

    #expect(
      !verifier.verify(
        keyId: try DirectoryFixture.keyId(),
        message: Data(try DirectoryFixture.directoryCanonical().utf8),
        signatureB64Url: Base64Url.encode(signature)))
  }

  @Test("checks a signature against the anchors it is given and no others")
  func checksTheAnchorsItIsGiven() throws {
    let keyId = try DirectoryFixture.keyId()
    let message = Data(try DirectoryFixture.directoryCanonical().utf8)
    let signature = try DirectoryFixture.directorySignature()
    let fixtureKey = (keyId: keyId, publicKey: try DirectoryFixture.publicKeyB64Url())
    let otherKey = (
      keyId: keyId,
      publicKey: Base64Url.encode(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
    )

    #expect(
      Ed25519Verifier(anchors: [fixtureKey])
        .verify(keyId: keyId, message: message, signatureB64Url: signature))
    // The shipped anchors hold the fixture's key, and are not asked
    #expect(
      !Ed25519Verifier(anchors: []).verify(
        keyId: keyId, message: message, signatureB64Url: signature))
    #expect(
      !Ed25519Verifier(anchors: [otherKey])
        .verify(keyId: keyId, message: message, signatureB64Url: signature))
  }

  // MARK: - The debug build's fixture key

  #if DEBUG
    @Test("holds the fixture's key alone as the debug build's fixture anchor")
    func holdsTheFixtureKey() throws {
      #expect(DirectoryTrustAnchors.fixtureAnchors.map(\.keyId) == [try DirectoryFixture.keyId()])
      #expect(
        DirectoryTrustAnchors.fixtureAnchors.map(\.publicKey)
          == [try DirectoryFixture.publicKeyB64Url()])
    }

    @Test("verifies the fixture with the debug build's fixture verifier, and no tampered copy")
    func fixtureVerifierVerifiesTheFixture() throws {
      let origin = "https://mediator.example.org"
      let tampered = try DirectoryFixture.directoryBody(mutatingFirstOrg: {
        $0.put("name", "Tampered")
      })

      let directory = try SignedDirectoryVerifier.fixture.verify(
        bodyBytes: Data(try DirectoryFixture.directoryBody().utf8), mediatorOrigin: origin,
        minVersion: 0, freshAt: nil
      ).directory

      #expect(directory.orgs.map(\.id) == ["org_demo_news", "org_zero"])
      #expect(throws: DirectoryRejectedError.signatureDidNotVerify) {
        try SignedDirectoryVerifier.fixture.verify(
          bodyBytes: Data(tampered.utf8), mediatorOrigin: origin, minVersion: 0, freshAt: nil)
      }
    }
  #endif
}
