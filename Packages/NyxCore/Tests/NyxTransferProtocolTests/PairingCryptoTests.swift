import CryptoKit
import NyxFoundation
import Testing

@testable import NyxTransferProtocol

/// The port of nyx-android's `PairingCryptoTest`, and the key agreement against the vectors
/// nyx-android's own `PairingCrypto` (Tink's X25519 and HKDF) wrote.
struct PairingCryptoTests {
  private let qr = Array("the-qr-string".utf8)
  private let sid = (0..<16).map { UInt8($0) }
  private let psk = SecretBytes(copying: (0..<16).map { UInt8($0 + 100) })

  @Test("should derive the same key and SAS on both sides")
  func bothSidesDeriveTheSameKeyAndSas() throws {
    let old = PairingCrypto.generateKeyPair()
    let new = PairingCrypto.generateKeyPair()
    let transcript = PairingCrypto.transcript(qrBytes: qr, pkNew: new.publicKey)
    let kOld = try PairingCrypto.deriveSessionKey(
      ownPrivate: old, peerPublic: new.publicKey, sid: sid, transcript: transcript)
    let kNew = try PairingCrypto.deriveSessionKey(
      ownPrivate: new, peerPublic: old.publicKey, sid: sid, transcript: transcript)
    #expect(kOld.count == 32)
    #expect(kOld.array == kNew.array)
    let sas = PairingCrypto.sas(key: kOld)
    #expect(sas == PairingCrypto.sas(key: kNew))
    #expect(sas.utf8.count == 6 && sas.utf8.allSatisfy { (0x30...0x39).contains($0) })
    #expect(PairingCrypto.confirmTag(key: kOld) == PairingCrypto.confirmTag(key: kNew))
  }

  @Test("should make the transcript the QR bytes then the new public key")
  func transcriptIsQrBytesThenNewPublicKey() {
    let pk = [UInt8](repeating: 9, count: 32)
    #expect(PairingCrypto.transcript(qrBytes: qr, pkNew: pk) == qr + pk)
  }

  @Test("should verify a proof and refuse a wrong psk")
  func proofVerifiesAndAWrongPskIsRefused() {
    let pk = PairingCrypto.generateKeyPair().publicKey
    let transcript = PairingCrypto.transcript(qrBytes: qr, pkNew: pk)
    var proof = PairingCrypto.proof(psk: psk, transcript: transcript)
    #expect(PairingCrypto.verifyProof(psk: psk, transcript: transcript, proof: proof))
    let other = SecretBytes(copying: [UInt8](repeating: 7, count: 16))
    #expect(!PairingCrypto.verifyProof(psk: other, transcript: transcript, proof: proof))
    let longer = PairingCrypto.transcript(qrBytes: qr + [1], pkNew: pk)
    #expect(!PairingCrypto.verifyProof(psk: psk, transcript: longer, proof: proof))
    #expect(
      !PairingCrypto.verifyProof(psk: psk, transcript: transcript, proof: Array(proof.prefix(31))))
    proof[0] ^= 1
    #expect(!PairingCrypto.verifyProof(psk: psk, transcript: transcript, proof: proof))
  }

  @Test("should give a different SAS on each side when a public key is substituted")
  func aSubstitutedPublicKeyGivesDifferentSasOnEachSide() throws {
    let old = PairingCrypto.generateKeyPair()
    let new = PairingCrypto.generateKeyPair()
    let mitm = PairingCrypto.generateKeyPair()
    // The new phone talks to the attacker, who answers with its own key as the old phone's; the
    // attacker also relays a substituted pk_new to the old phone.
    let newSide = try PairingCrypto.deriveSessionKey(
      ownPrivate: new, peerPublic: mitm.publicKey, sid: sid,
      transcript: PairingCrypto.transcript(qrBytes: qr, pkNew: new.publicKey))
    let oldSide = try PairingCrypto.deriveSessionKey(
      ownPrivate: old, peerPublic: mitm.publicKey, sid: sid,
      transcript: PairingCrypto.transcript(qrBytes: qr, pkNew: mitm.publicKey))
    #expect(PairingCrypto.sas(key: newSide) != PairingCrypto.sas(key: oldSide))
    #expect(
      !PairingCrypto.constantTimeEquals(
        PairingCrypto.confirmTag(key: newSide), PairingCrypto.confirmTag(key: oldSide)))
  }

  @Test("should refuse every low-order and non-canonical peer key")
  func everyLowOrderAndNonCanonicalPeerKeyIsRefused() throws {
    let me = PairingCrypto.generateKeyPair()
    let points = [
      "0000000000000000000000000000000000000000000000000000000000000000",  // order 4 (u = 0)
      "0100000000000000000000000000000000000000000000000000000000000000",  // order 4 (u = 1)
      "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",  // order 8
      "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",  // order 8
      "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",  // p - 1
      "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",  // p (non-canonical 0)
      "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",  // p + 1
    ]
    for point in points {
      #expect(throws: PairingError.invalidPeerKey, "\(point)") {
        _ = try PairingCrypto.deriveSessionKey(
          ownPrivate: me, peerPublic: Hex.bytes(point), sid: sid, transcript: qr)
      }
    }
  }

  @Test("should keep the archive and ack keys apart from each other and from K")
  func archiveAndAckKeysAreDistinctFromEachOtherAndFromK() {
    let k = SecretBytes(copying: (0..<32).map { UInt8($0) })
    let archive = PairingCrypto.archiveKey(key: k)
    let ack = PairingCrypto.ackKey(key: k)
    #expect(archive.count == 32)
    #expect(archive.array != k.array)
    #expect(archive.array != ack.array)
    #expect(PairingCrypto.ackTag(ackKey: ack) != PairingCrypto.confirmTag(key: k))
  }

  @Test("should refuse a low-order peer key")
  func aLowOrderPeerKeyIsRefused() {
    let me = PairingCrypto.generateKeyPair()
    #expect(throws: PairingError.invalidPeerKey) {
      _ = try PairingCrypto.deriveSessionKey(
        ownPrivate: me, peerPublic: [UInt8](repeating: 0, count: 32), sid: sid, transcript: qr)
    }
  }

  // MARK: - Beyond nyx-android's tests

  @Test("should refuse a peer key that is not 32 bytes")
  func shortAndLongPeerKeys() {
    let me = PairingCrypto.generateKeyPair()
    for size in [0, 31, 33] {
      #expect(throws: PairingError.invalidPeerKey, "\(size) bytes") {
        _ = try PairingCrypto.deriveSessionKey(
          ownPrivate: me, peerPublic: [UInt8](repeating: 9, count: size), sid: sid, transcript: qr)
      }
    }
  }

  @Test("should compare in full and refuse different lengths")
  func constantTimeEquality() {
    #expect(PairingCrypto.constantTimeEquals([], []))
    #expect(PairingCrypto.constantTimeEquals([1, 2, 3], [1, 2, 3]))
    #expect(!PairingCrypto.constantTimeEquals([1, 2, 3], [1, 2, 4]))
    #expect(!PairingCrypto.constantTimeEquals([1, 2, 3], [1, 2]))
    #expect(!PairingCrypto.constantTimeEquals([0x80, 0, 0], [0, 0, 0]))
  }

  @Test("should say nothing of a key pair in its description")
  func descriptionHidesTheKey() {
    #expect(String(describing: PairingCrypto.generateKeyPair()) == "KeyPair")
  }

  // MARK: - Against nyx-android's own output

  private func keyPair(_ hex: String) throws -> PairingCrypto.KeyPair {
    try PairingCrypto.KeyPair(privateKey: Hex.bytes(hex))
  }

  @Test("should derive every value nyx-android's PairingCrypto derived for fixed keys")
  func sessionsAgreeWithAndroid() throws {
    let fixture = try TransferFixture.load()
    #expect(fixture.pairing.cases.count >= 5)
    for pair in fixture.pairing.cases {
      let oldPair = try keyPair(pair.oldPrivate)
      let newPair = try keyPair(pair.newPrivate)
      #expect(Hex.text(oldPair.publicKey) == pair.oldPublic, "\(pair.name)")
      #expect(Hex.text(newPair.publicKey) == pair.newPublic, "\(pair.name)")
      let transcript = PairingCrypto.transcript(
        qrBytes: Array(pair.qr.utf8), pkNew: newPair.publicKey)
      #expect(Hex.text(SHA256.hash(data: transcript)) == pair.transcriptSha256, "\(pair.name)")
      let psk = SecretBytes(copying: Hex.bytes(pair.psk))
      let proof = PairingCrypto.proof(psk: psk, transcript: transcript)
      #expect(Hex.text(proof) == pair.proof, "\(pair.name)")
      #expect(PairingCrypto.verifyProof(psk: psk, transcript: transcript, proof: proof))
      let sid = Hex.bytes(pair.sid)
      let keyOld = try PairingCrypto.deriveSessionKey(
        ownPrivate: oldPair, peerPublic: newPair.publicKey, sid: sid, transcript: transcript)
      let keyNew = try PairingCrypto.deriveSessionKey(
        ownPrivate: newPair, peerPublic: oldPair.publicKey, sid: sid, transcript: transcript)
      #expect(Hex.text(keyOld.array) == pair.key, "\(pair.name)")
      #expect(keyOld.array == keyNew.array, "\(pair.name)")
      #expect(PairingCrypto.sas(key: keyOld) == pair.sas, "\(pair.name)")
      #expect(Hex.text(PairingCrypto.confirmTag(key: keyOld)) == pair.confirmTag, "\(pair.name)")
      #expect(
        Hex.text(PairingCrypto.archiveKey(key: keyOld).array) == pair.archiveKey, "\(pair.name)")
      let ackKey = PairingCrypto.ackKey(key: keyOld)
      #expect(Hex.text(ackKey.array) == pair.ackKey, "\(pair.name)")
      #expect(Hex.text(PairingCrypto.ackTag(ackKey: ackKey)) == pair.ackTag, "\(pair.name)")
    }
  }

  @Test("should keep the leading zeros of a SAS")
  func sasWithLeadingZeros() throws {
    let fixture = try TransferFixture.load()
    let sases = fixture.pairing.cases.map(\.sas)
    #expect(sases.contains { $0.hasPrefix("0") && !$0.hasPrefix("00") })
    #expect(sases.contains { $0.hasPrefix("00") })
    #expect(sases.allSatisfy { $0.utf8.count == 6 })
  }

  @Test("should derive every tag nyx-android derived from a fixed K")
  func fixedKeyDerivations() throws {
    let fixed = try TransferFixture.load().pairing.fromFixedKey
    let key = SecretBytes(copying: Hex.bytes(fixed.key))
    #expect(PairingCrypto.sas(key: key) == fixed.sas)
    #expect(Hex.text(PairingCrypto.confirmTag(key: key)) == fixed.confirmTag)
    #expect(Hex.text(PairingCrypto.archiveKey(key: key).array) == fixed.archiveKey)
    let ackKey = PairingCrypto.ackKey(key: key)
    #expect(Hex.text(ackKey.array) == fixed.ackKey)
    #expect(Hex.text(PairingCrypto.ackTag(ackKey: ackKey)) == fixed.ackTag)
  }

  @Test("should give the two sides of a substituted key the SAS and tag nyx-android gave them")
  func manInTheMiddleAgreesWithAndroid() throws {
    let mitm = try TransferFixture.load().pairing.mitm
    let old = try keyPair(mitm.oldPrivate)
    let new = try keyPair(mitm.newPrivate)
    let attacker = try keyPair(mitm.attackerPrivate)
    let sid = Hex.bytes(mitm.sid)
    let qrBytes = Array(mitm.qr.utf8)
    let newSide = try PairingCrypto.deriveSessionKey(
      ownPrivate: new, peerPublic: attacker.publicKey, sid: sid,
      transcript: PairingCrypto.transcript(qrBytes: qrBytes, pkNew: new.publicKey))
    let oldSide = try PairingCrypto.deriveSessionKey(
      ownPrivate: old, peerPublic: attacker.publicKey, sid: sid,
      transcript: PairingCrypto.transcript(qrBytes: qrBytes, pkNew: attacker.publicKey))
    #expect(PairingCrypto.sas(key: newSide) == mitm.newSideSas)
    #expect(PairingCrypto.sas(key: oldSide) == mitm.oldSideSas)
    #expect(Hex.text(PairingCrypto.confirmTag(key: newSide)) == mitm.newSideConfirmTag)
    #expect(Hex.text(PairingCrypto.confirmTag(key: oldSide)) == mitm.oldSideConfirmTag)
    #expect(mitm.newSideSas != mitm.oldSideSas)
  }

  @Test("should refuse every point nyx-android's Tink refused, and take the one it took")
  func lowOrderPointsAgreeWithAndroid() throws {
    let fixture = try TransferFixture.load()
    let me = try keyPair("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4")
    #expect(fixture.pairing.lowOrder.count == 10)
    for point in fixture.pairing.lowOrder {
      let accepted: Bool
      do {
        _ = try PairingCrypto.deriveSessionKey(
          ownPrivate: me, peerPublic: Hex.bytes(point.point), sid: [UInt8](repeating: 0, count: 16),
          transcript: Array("qr".utf8))
        accepted = true
      } catch {
        accepted = false
      }
      #expect(accepted == !point.refused, "\(point.name)")
    }
  }
}
