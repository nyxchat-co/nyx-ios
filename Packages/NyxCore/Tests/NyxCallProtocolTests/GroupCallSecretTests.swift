import Foundation
import NyxFixtures
import Testing

@testable import NyxCallProtocol

/// The derivations of a group call's secret, against the vectors both apps pin: the secret is the
/// bytes 0 to 31, and every value was made with HKDF-SHA256 (empty salt) outside Swift.
@Suite("GroupCallSecret")
struct GroupCallSecretTests {
  private let secret = GroupCallSecret(encoded: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")!

  @Test("derives the join token, room, pid key, ratchet salt and verifier from the vectors")
  func derivations() {
    #expect(secret.joinAuth == "RESnzWjHm1nIr58egZUX_3DeA-_bUBcOna31yIMWtkM")
    #expect(secret.room == "602c6d897b1fe5d5f1ef2c47b308b4b8")
    #expect(
      secret.pidKey.map { String(format: "%02x", $0) }.joined()
        == "e83403badcd33f21c63cff66ceb5ad599449886a067bd250f21dc073b162bb68")
    #expect(
      secret.ratchetSalt.map { String(format: "%02x", $0) }.joined()
        == "708cc3e66206053eec68e6f8e3245f87d96d6092760ebe54d7418cbc4c992200")
    #expect(secret.roomAuth == "bj-wEX566NhLCdZPyTZVIKPMGSSYuApNx7Iz2iw2vt8")
  }

  @Test("derives the data channel key from the vector")
  func dcKeyVector() throws {
    let json = try #require(
      try JSONSerialization.jsonObject(with: Fixtures.data("group-calls-vectors.json"))
        as? [String: Any])
    let vector = try #require(json["data_channel"] as? [String: String])
    let expected = try #require(vector["dc_key_hex"])

    #expect(secret.dcKey.map { String(format: "%02x", $0) }.joined() == expected)
  }

  @Test("reads only 32 bytes of unpadded base64url")
  func readsOnlyThirtyTwoBytes() {
    #expect(GroupCallSecret(encoded: "AAEC") == nil)
    #expect(GroupCallSecret(encoded: secret.encoded + "AA") == nil)
    #expect(GroupCallSecret(encoded: secret.encoded) == secret)
    #expect(GroupCallSecret.random() != GroupCallSecret.random())
  }

  @Test("a pid is the nonce and the tag of the DID, as the vector says")
  func pidVector() {
    let nonce = Data([1, 2, 3, 4, 5, 6, 7, 8])

    #expect(
      GroupCallPid.make(secret: secret, groupDid: "did:peer:2.group-a", nonce: nonce)
        == "0102030405060708dbfa359232ac1e06")
    #expect(
      GroupCallPid.make(secret: secret, groupDid: "did:peer:2.group-b", nonce: nonce)
        == "0102030405060708a0578d7ff63439cd")
  }

  @Test("maps a pid to the roster member that tags it, and to nobody else")
  func pidMapping() {
    let roster = ["did:peer:2.group-a", "did:peer:2.group-b", "did:peer:2.group-c"]
    let pid = GroupCallPid.make(secret: secret, groupDid: roster[1])

    #expect(GroupCallPid.member(of: pid, secret: secret, roster: roster) == roster[1])
    // A member who left is no longer on the roster
    #expect(GroupCallPid.member(of: pid, secret: secret, roster: [roster[0], roster[2]]) == nil)
    // Another call's secret tags nothing here
    #expect(GroupCallPid.member(of: pid, secret: .random(), roster: roster) == nil)
    #expect(GroupCallPid.member(of: "00", secret: secret, roster: roster) == nil)
    #expect(
      GroupCallPid.member(of: String(repeating: "z", count: 32), secret: secret, roster: roster)
        == nil)
  }

  @Test("a new join has a new pid")
  func pidIsNewAtEveryJoin() {
    #expect(
      GroupCallPid.make(secret: secret, groupDid: "did:peer:2.group-a")
        != GroupCallPid.make(secret: secret, groupDid: "did:peer:2.group-a"))
  }
}
