import CryptoKit
import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNavia

/// The known-answer file of the call ring token (`call_token_kat.json`, the file navia's own tests
/// replay), through `NaviaManager` over the real bindings: each side holds only the X25519 secret of
/// its own DID, and the tokens and verifiers it derives are the ones the file records.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct CallTokenVectorsTests {
  private struct Party: Decodable {
    let did: String
    let secretId: String
    let x25519Secret: String
    let x25519Public: String

    enum CodingKeys: String, CodingKey {
      case did
      case secretId = "secret_id"
      case x25519Secret = "x25519_secret"
      case x25519Public = "x25519_public"
    }
  }

  private struct Direction: Decodable {
    let token: String
    let tokenB64url: String
    let verifier: String
    let verifierB64url: String

    enum CodingKeys: String, CodingKey {
      case token, verifier
      case tokenB64url = "token_b64url"
      case verifierB64url = "verifier_b64url"
    }
  }

  private struct Vectors: Decodable {
    let verifierLabel: String
    let alice: Party
    let bob: Party
    let aliceRingsBob: Direction
    let bobRingsAlice: Direction

    enum CodingKeys: String, CodingKey {
      case alice, bob
      case verifierLabel = "verifier_label"
      case aliceRingsBob = "alice_rings_bob"
      case bobRingsAlice = "bob_rings_alice"
    }
  }

  private let folder = TemporaryFolder("NyxNaviaCallTokenTests")

  private func vectors() throws -> Vectors {
    try JSONDecoder().decode(Vectors.self, from: Fixtures.data("call_token_kat.json"))
  }

  private func hex(_ text: String) -> Data {
    var bytes = Data()
    var index = text.startIndex
    while index < text.endIndex {
      let next = text.index(index, offsetBy: 2)
      bytes.append(UInt8(text[index..<next], radix: 16) ?? 0)
      index = next
    }
    return bytes
  }

  /// A manager whose store holds the `#key-2` secret of `party` and nothing else of it.
  private func manager(_ name: String, holding party: Party) async throws -> NaviaManager {
    let manager = NaviaManager(
      keyGate: KeyGate.opened(.testKeys(naviaSeed: [UInt8](repeating: 9, count: 32))),
      mediatorOrigin: MediatorOriginConfig(origin: nil),
      storage: NaviaStorage(
        directory: folder.url.appending(path: name, directoryHint: .isDirectory)))
    let secret: [String: Any] = [
      "id": party.secretId, "type": "JsonWebKey2020",
      "privateKeyJwk": [
        "kty": "OKP", "crv": "X25519",
        "d": Base64Url.encode(hex(party.x25519Secret)),
        "x": Base64Url.encode(hex(party.x25519Public)),
      ],
    ]
    let value = [UInt8](try JSONSerialization.data(withJSONObject: secret))
    try await manager.importEntries(
      category: "secret", entries: [NaviaRawEntry(key: party.secretId, value: value)])
    return manager
  }

  @Test(
    "each side derives the token that rings the other and the verifier of the one that rings it")
  func replaysTheKnownAnswers() async throws {
    let kat = try vectors()
    let alice = try await manager("alice", holding: kat.alice)
    let bob = try await manager("bob", holding: kat.bob)

    let aliceRingsBob = try await alice.callTokenIfOpen(ownDid: kat.alice.did, peerDid: kat.bob.did)
    let bobVerifies = try await bob.callVerifierIfOpen(ownDid: kat.bob.did, peerDid: kat.alice.did)
    let bobRingsAlice = try await bob.callTokenIfOpen(ownDid: kat.bob.did, peerDid: kat.alice.did)
    let aliceVerifies = try await alice.callVerifierIfOpen(
      ownDid: kat.alice.did, peerDid: kat.bob.did)

    #expect(aliceRingsBob == hex(kat.aliceRingsBob.token))
    #expect(Base64Url.encode(aliceRingsBob) == kat.aliceRingsBob.tokenB64url)
    #expect(bobVerifies == hex(kat.aliceRingsBob.verifier))
    #expect(Base64Url.encode(bobVerifies) == kat.aliceRingsBob.verifierB64url)
    #expect(bobRingsAlice == hex(kat.bobRingsAlice.token))
    #expect(aliceVerifies == hex(kat.bobRingsAlice.verifier))
    #expect(Base64Url.encode(aliceVerifies) == kat.bobRingsAlice.verifierB64url)
  }

  @Test("a token hashes, under the verifier label, to the verifier of the side it rings")
  func tokenHashesToTheVerifier() async throws {
    let kat = try vectors()
    let alice = try await manager("alice", holding: kat.alice)
    let bob = try await manager("bob", holding: kat.bob)

    let token = try await alice.callTokenIfOpen(ownDid: kat.alice.did, peerDid: kat.bob.did)
    let verifier = try await bob.callVerifierIfOpen(ownDid: kat.bob.did, peerDid: kat.alice.did)

    let hashed = Data(SHA256.hash(data: Data(kat.verifierLabel.utf8) + token))
    #expect(hashed == verifier)
  }

  @Test("a DID whose secret the store does not hold has no token")
  func unknownOwnDid() async throws {
    let kat = try vectors()
    let bob = try await manager("bob", holding: kat.bob)

    await #expect(throws: DidCommError.self) {
      _ = try await bob.callTokenIfOpen(ownDid: kat.alice.did, peerDid: kat.bob.did)
    }
  }
}
