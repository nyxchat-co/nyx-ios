import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The vectors of contact recognition, from `scripts/fixtures/dedupe/generate.py`: nyx-android reads
/// the same file.
@Suite
struct ContactDedupeFixtureTests {
  private let fixture: JSONObject

  init() throws {
    fixture = try JSONObject(
      parsing: String(decoding: Fixtures.data("contact_dedupe_fixture.json"), as: UTF8.self))
  }

  private func bytes(_ name: String) throws -> [UInt8] {
    try #require(Base64Url.decode(fixture.optString(name))).map { $0 }
  }

  @Test("derives the tag from the pair, the code's DID and its nonce, and binds all three")
  func derivesTheTag() throws {
    let pair = try bytes("pair")
    let did = fixture.optString("code_did")
    let nonce = fixture.optString("nonce")

    #expect(
      ContactFingerprint.knownTag(pair: pair, codeDid: did, nonce: nonce) == (try bytes("tag")))
    #expect(
      ContactFingerprint.mendTag(pair: pair, codeDid: did, nonce: nonce) == (try bytes("mend_tag")))
    #expect(
      ContactFingerprint.knownTag(pair: try bytes("other_pair"), codeDid: did, nonce: nonce)
        == (try bytes("other_pair_tag")))
    #expect(
      ContactFingerprint.knownTag(pair: pair, codeDid: did, nonce: fixture.optString("other_nonce"))
        == (try bytes("other_nonce_tag")))
  }

  @Test("opens the sealed set under the code's own locator and finds the real tag in it")
  func opensTheBlob() throws {
    let did = fixture.optString("code_did")
    let nonce = fixture.optString("nonce")
    let locator = KnownTagsBlob.locate(codeDid: did, nonce: nonce)

    #expect(locator.id == fixture.optString("blob_id"))
    let set = try #require(KnownTagsBlob.open(fixture.optString("blob"), under: locator))
    #expect(set.contains(try bytes("tag")))
    #expect(!set.contains(try bytes("other_pair_tag")))
    #expect(
      KnownTagsBlob.open(
        fixture.optString("blob"),
        under: KnownTagsBlob.locate(codeDid: did, nonce: fixture.optString("other_nonce"))) == nil)
    #expect(KnownTags(bytes: try bytes("known")) == set)
  }

  @Test("seals a set that opens again, always at the size of a word-code slot")
  func sealsTheSet() throws {
    let locator = KnownTagsBlob.locate(codeDid: "did:x", nonce: "n")
    let tag = ContactFingerprint.knownTag(pair: try bytes("pair"), codeDid: "did:x", nonce: "n")
    let blob = try KnownTagsBlob.seal(KnownTags.build([tag]), under: locator)

    #expect(blob.count == 4134)
    #expect(KnownTagsBlob.open(blob, under: locator)?.contains(tag) == true)
    let flipped = String(blob.dropFirst()) + (blob.first == "A" ? "B" : "A")
    #expect(KnownTagsBlob.open(flipped, under: locator) == nil)
  }

  @Test("builds a set of exactly 512 tags however many chats there are")
  func buildsTheSet() {
    #expect(KnownTags.build([]).count == KnownTags.byteCount)
    #expect(
      KnownTags.build(Array(repeating: [1, 2, 3, 4, 5, 6], count: 700)).count == KnownTags.byteCount
    )
  }

  @Test("derives the merge proof and the confirm proof as the reference wrote them")
  func derivesTheProofs() throws {
    let pair = try bytes("pair")
    let didSelf = fixture.optString("did_new_self")
    let didPeer = fixture.optString("did_new_peer")
    let proof = try bytes("merge_proof")

    #expect(
      ContactFingerprint.mergeProof(pair: pair, didNewSelf: didSelf, didNewPeer: didPeer) == proof)
    #expect(
      ContactFingerprint.isMergeProof(
        pair: pair, didNewSelf: didSelf, didNewPeer: didPeer, proof: proof))
    #expect(
      !ContactFingerprint.isMergeProof(
        pair: pair, didNewSelf: didPeer, didNewPeer: didSelf, proof: proof))
    #expect(
      !ContactFingerprint.isMergeProof(
        pair: try bytes("other_pair"), didNewSelf: didSelf, didNewPeer: didPeer, proof: proof))

    let confirm = ContactFingerprint.confirmProof(
      nonce: fixture.optString("nonce"), pairFp: try bytes("pair_fp_stand_in"),
      codeDid: fixture.optString("code_did"))
    #expect(confirm == (try bytes("confirm_proof")))
  }

  @Test("writes a contact-merge frame the receiver reads back")
  func writesTheMergeFrame() throws {
    let body = ContactMergeBody(
      didNewSelf: "did:new-a", didNewPeer: "did:new-b", proof: try bytes("merge_proof"))
    let frame = try JSONObject(
      parsing: ContactMergeBody.frameOf(body, from: "did:old-a", to: "did:old-b"))

    #expect(frame.optString("type") == DIDCommType.contactMerge.rawValue)
    #expect(ContactMergeBody.decode(frame.opt("body")) == body)
    #expect(ContactMergeBody.decode(.object(JSONObject(["did_new_self": .string("x")]))) == nil)
  }
}
