import Foundation
@preconcurrency import Navia
import NyxFixtures
import NyxProtocol
import Testing

@testable import NyxNavia

/// The known-answer file of `navia-ratchet` (`ratchet-v3.json`, the file its own Rust tests and
/// Android's replay), replayed through `NaviaRatchetCrypto` over the real vodozemac engine: every
/// message decrypts to its plaintext in delivery order, each from the receiver's state blob the file
/// records, the receiver's post-quantum epoch after each message is the recorded one, and every
/// negative case fails with its code. Navia's `SPMSmoke` replays the same file through the bare
/// bindings.
@Suite
struct RatchetVectorsTests {
  private struct Vectors: Decodable {
    struct Step: Decodable {
      let from: String
      let kind: String
      let plaintext: String
      let ct: String
      let state: String
      let epoch: UInt32
    }

    struct Negative: Decodable {
      let name: String
      let op: String
      let state: String
      let ct: String
      let pinnedIk: String?
      let pickleKey: String?
      let expect: String
    }

    let version: Int
    let pickleKey: String
    let aliceAccount: String
    let aliceIk: String
    let aliceSession: String
    let bobAccount: String
    let bobIk: String
    let bobOtk: String
    let bobKem: String
    let bobCaps: UInt8
    let kh: String
    let sessionId: String
    let messages: [Step]
    let negative: [Negative]
  }

  private func vectors() throws -> Vectors {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(Vectors.self, from: Fixtures.data("ratchet-v3.json"))
  }

  private func bytes(_ text: String) throws -> Data {
    try #require(Data(base64Encoded: text))
  }

  @Test("every message of the file decrypts to its plaintext, in delivery order")
  func messagesDecrypt() throws {
    let v = try vectors()
    #expect(v.version == 3)
    let crypto = try NaviaRatchetCrypto(pickleKey: bytes(v.pickleKey))
    let engine = try RatchetEngine(pickleKey: bytes(v.pickleKey))
    let aliceIk = try bytes(v.aliceIk)
    #expect(try crypto.sessionId(session: bytes(v.aliceSession)) == v.sessionId)
    #expect(v.messages.count == 13)
    #expect(try #require(v.messages.last).epoch >= 2)

    for (index, step) in v.messages.enumerated() {
      let ct = try bytes(step.ct)
      let isPreKey = step.kind == "pre_key"
      #expect(crypto.isPreKey(ct) == isPreKey, "message \(index): is_pre_key")
      if isPreKey { #expect(try crypto.preKeySessionId(ct) == v.sessionId) }

      let session: Data
      let plaintext: Data
      if index == 0 {
        // Bob's account and the first pre-key message, with Alice's identity key pinned
        let inbound = try crypto.acceptInbound(
          account: bytes(step.state), pinnedPeerIk: aliceIk, ct: ct)
        #expect(inbound.peerIk == aliceIk)
        session = inbound.session
        plaintext = inbound.plaintext
      } else {
        let decrypted = try crypto.decrypt(session: bytes(step.state), ct: ct)
        session = decrypted.session
        plaintext = decrypted.plaintext
      }
      #expect(try crypto.sessionId(session: session) == v.sessionId, "message \(index)")
      #expect(try plaintext == bytes(step.plaintext), "message \(index): plaintext")
      #expect(try engine.sessionPqEpoch(session: session) == step.epoch, "message \(index): epoch")
    }
  }

  @Test("a pre-key message gives the one-time key of its bundle; a normal or short one is refused")
  func preKeyOneTimeKey() throws {
    let v = try vectors()
    let crypto = try NaviaRatchetCrypto(pickleKey: bytes(v.pickleKey))
    let preKey = try #require(v.messages.first { $0.kind == "pre_key" })
    let normal = try #require(v.messages.first { $0.kind != "pre_key" })

    #expect(try crypto.preKeyOneTimeKey(bytes(preKey.ct)) == bytes(v.bobOtk))
    let refusedNormal = #expect(throws: RatchetCryptoError.self) {
      _ = try crypto.preKeyOneTimeKey(bytes(normal.ct))
    }
    #expect(refusedNormal?.failure == .malformed)
    let refusedShort = #expect(throws: RatchetCryptoError.self) {
      _ = try crypto.preKeyOneTimeKey(Data(bytes(preKey.ct).prefix(20)))
    }
    #expect(refusedShort?.failure == .malformed)
  }

  @Test(
    "the file's bundle has the kh the platform's SHA-256 gives, and starts a session Bob accepts")
  func bundleAndKh() throws {
    let v = try vectors()
    let crypto = try NaviaRatchetCrypto(pickleKey: bytes(v.pickleKey))
    let kem = try bytes(v.bobKem)
    let bundle = PeerBundle(
      ik: try bytes(v.bobIk), otk: try bytes(v.bobOtk), kem: kem, caps: v.bobCaps)

    #expect(kem.count == 1184)
    #expect(bundle.inviteKeys().kh == (try bytes(v.kh)))
    #expect(ratchetKemHash(kem: kem) == (try bytes(v.kh)))
    #expect(bundle.inviteKeys().bundle(with: kem) == bundle)

    // The bundle's fields reach the engine as they are: Bob's account accepts the fresh session
    let aliceIk = try bytes(v.aliceIk)
    let fresh = try crypto.startOutbound(
      account: bytes(v.aliceAccount), peerIk: bundle.ik, peerOtk: bundle.otk, peerKem: bundle.kem,
      peerCaps: bundle.caps)
    let sent = try crypto.encrypt(session: fresh, plaintext: Data("fresh".utf8))
    let accepted = try crypto.acceptInbound(
      account: bytes(v.bobAccount), pinnedPeerIk: aliceIk, ct: sent.ct)
    #expect(accepted.plaintext == Data("fresh".utf8))

    // A changed capability byte is not the bundle that was published
    let changed = try crypto.startOutbound(
      account: bytes(v.aliceAccount), peerIk: bundle.ik, peerOtk: bundle.otk, peerKem: bundle.kem,
      peerCaps: bundle.caps ^ 1)
    let forged = try crypto.encrypt(session: changed, plaintext: Data("fresh".utf8))
    let refused = #expect(throws: RatchetCryptoError.self) {
      _ = try crypto.acceptInbound(
        account: bytes(v.bobAccount), pinnedPeerIk: aliceIk, ct: forged.ct)
    }
    #expect(refused?.failure == .badMac)
  }

  @Test("every negative case of the file fails with its code")
  func negativesFail() throws {
    let v = try vectors()
    #expect(v.negative.count == 13)
    for item in v.negative {
      let crypto = try NaviaRatchetCrypto(pickleKey: bytes(item.pickleKey ?? v.pickleKey))
      let state = try bytes(item.state)
      let ct = try bytes(item.ct)
      let expected = RatchetFailure(rawValue: item.expect.uppercased())

      let error = #expect(throws: RatchetCryptoError.self, "\(item.name)") {
        switch item.op {
        case "accept_inbound":
          _ = try crypto.acceptInbound(
            account: state, pinnedPeerIk: try item.pinnedIk.map(bytes), ct: ct)
        default:
          _ = try crypto.decrypt(session: state, ct: ct)
        }
      }
      #expect(error?.failure == expected, "\(item.name)")
    }
  }
}
