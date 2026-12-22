import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The values contact verification derives from the DIDs of a chat, against the fixture's
/// reference script, and the verification link built on them (nyx-android's
/// `ControlFramesFixtureTest` and `VerifyLinkCodecTest`).
@Suite
struct ContactVerificationCodecsTests {
  private let mine = "did:peer:2.Ez6LSmine"
  private let theirs = "did:peer:2.Ez6LStheirs"
  private let host = InviteLinkCodec.inviteHost

  private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

  @Test("derives the fingerprints, the digits and the link payloads the reference script wrote")
  func derivesTheFixtureValues() throws {
    let entry = try #require(try ControlFramesFixture.entries("fingerprints").first)
    let a = entry.optString("did_a")
    let b = entry.optString("did_b")

    #expect(hex(ContactFingerprint.fp(a)) == entry.optString("fp_a"))
    #expect(hex(ContactFingerprint.fp(b)) == entry.optString("fp_b"))
    // the pair and its digits read the same on both sides; the link points one way
    for (first, second) in [(a, b), (b, a)] {
      #expect(hex(ContactFingerprint.pairFp(first, second)) == entry.optString("pair_fp"))
      #expect(ContactFingerprint.digits(first, second) == entry.optString("digits"))
    }
    #expect(ContactFingerprint.digits(a, b).count == 60)
    #expect(
      ContactFingerprint.linkPayload(mine: a, theirs: b) == entry.optString("link_payload_a_b"))
    #expect(
      ContactFingerprint.linkPayload(mine: b, theirs: a) == entry.optString("link_payload_b_a"))
  }

  @Test("carries the fingerprints of both DIDs, the sender first, in a link on the verify path")
  func encodesTheLink() throws {
    let text = VerifyLinkCodec.encode(mine: mine, theirs: theirs)
    let payload = ContactFingerprint.linkPayload(mine: mine, theirs: theirs)

    #expect(text == "https://\(host)/v#\(payload)")
    let link = try #require(VerifyLinkCodec.decode(text))
    #expect(
      link
        == VerifyLink(sender: ContactFingerprint.fp(mine), receiver: ContactFingerprint.fp(theirs)))
    #expect(link.description == "VerifyLink")
    let back = try #require(
      VerifyLinkCodec.decode(VerifyLinkCodec.encode(mine: theirs, theirs: mine)))
    #expect(back.sender == link.receiver)
  }

  @Test("refuses every address and payload that is not exactly a verification link")
  func refusesWhatIsNotALink() {
    let payload = ContactFingerprint.linkPayload(mine: mine, theirs: theirs)
    var wrongVersion = Array(Base64Url.decode(payload)!)
    wrongVersion[0] = 0x02
    let refused = [
      "https://example.org/v#\(payload)",
      "http://\(host)/v#\(payload)",
      "https://\(host)/i#\(payload)",
      "https://\(host)/v/#\(payload)",
      "https://\(host):8443/v#\(payload)",
      "https://user@\(host)/v#\(payload)",
      "https://\(host).evil.example/v#\(payload)",
      "https://\(host)/v?x=1#\(payload)",
      "https://\(host)/v",
      "https://\(host)/v#",
      "https://\(host)/v#\(payload.dropLast())",
      "https://\(host)/v#\(payload)AA",
      "https://\(host)/v#\(payload)=",
      "https://\(host)/v#\(String(repeating: "A", count: 500))",
      "https://\(host)/v#\(Base64Url.encode(wrongVersion))",
      "", " ", "not a uri", "https://", "\u{0}", "ht tp://x",
    ]

    for text in refused { #expect(VerifyLinkCodec.decode(text) == nil, "\(text)") }
  }

  @Test("finds a link among the words of a shared text, and nothing in other text")
  func findsALinkInText() {
    let link = VerifyLinkCodec.encode(mine: mine, theirs: theirs)

    for text in [
      link, "Open this link in Nyx to verify our chat: \(link)", "see (\(link)).",
      "line\r\n\(link)\r\n",
    ] {
      #expect(VerifyLinkCodec.appearsIn(text), "\(text)")
    }
    for text in ["https://\(host)/v#short", "nothing here", ""] {
      #expect(!VerifyLinkCodec.appearsIn(text), "\(text)")
    }
  }

  @Test("tells a link that reaches the verification page, in any spelling, from every other")
  func pointsAtTheVerificationPage() {
    let payload = ContactFingerprint.linkPayload(mine: mine, theirs: theirs)
    let reaching = [
      "https://\(host)/v#\(payload)", "HTTPS://\(host)/v#\(payload)",
      "Https://\(host.uppercased())/v#\(payload)", "http://\(host)/v#\(payload)",
      "https://\(host)/v", "https://\(host)/v#garbage", "https://\(host):8443/v#\(payload)",
      "  https://\(host)/v#\(payload) ",
      // it cannot be parsed and names the host
      "https://\(host)/v#a b",
    ]
    let other = [
      "https://\(host)/i#\(payload)", "https://example.com/v#\(payload)",
      "https://\(host).evil.example/v#\(payload)", "https://\(host)@evil.example/v#\(payload)",
      "ftp://\(host)/v#\(payload)", "https://example.com/page", "https://example.com/v#a b",
    ]

    for text in reaching { #expect(VerifyLinkCodec.pointsAtVerification(text), "\(text)") }
    for text in other { #expect(!VerifyLinkCodec.pointsAtVerification(text), "\(text)") }
  }

  @Test("writes a contact-confirm frame the receiver reads back, under a fresh id each time")
  func writesTheConfirmFrame() throws {
    let proof = (1...UInt8(ContactFingerprint.proofBytes)).map { $0 }

    let first = try JSONObject(
      parsing: ContactConfirmBody.frameOf(proof: proof, from: "did:a", to: "did:b"))
    let second = try JSONObject(
      parsing: ContactConfirmBody.frameOf(proof: proof, from: "did:a", to: "did:b"))

    #expect(first.optString("type") == DIDCommType.contactConfirm.rawValue)
    #expect(first.optString("from") == "did:a")
    #expect(first.optJSONArray("to")?.optString(0) == "did:b")
    #expect(ContactConfirmBody.decode(first.opt("body"))?.proof == proof)
    #expect(first.optString("id") != second.optString("id"))
  }
}
