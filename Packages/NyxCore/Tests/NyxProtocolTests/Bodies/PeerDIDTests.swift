import Foundation
import Testing

@testable import NyxProtocol

/// `PeerDID`: nyx-android's `PeerDidTest`, under its test names and with its inputs.
struct PeerDIDTests {
  /// A mediator DID in the shape the real one has: V key, E key, then a DIDComm service. The
  /// Android test's `MEDIATOR_DID`, which the data tests keep a copy of.
  static let mediatorDID =
    "did:peer:2.Vz6MkhhbR6xu5hBbrFzSdwbUJ9Dn9bkTaL8n6fNPKKXbAkqYW.Ez6LSghwSE437wnDE1pt3X6hVDUQzSjsHzinpX3XFvMjRJ9u3.SeyJ0IjoiZG0iLCJzIjp7InVyaSI6Imh0dHBzOi8vbWVkaWF0b3Iubnl4Y2hhdC5jbyIsImEiOlsiZGlkY29tbS92MiJdfX0"

  static let pairwiseKeys =
    "Ez6LSghwSE437wnDE1pt3X6hVDUQzSjsHzinpX3XFvMjRJ9u3.Vz6MkhhbR6xu5hBbrFzSdwbUJ9Dn9bkTaL8n6fNPKKXbAkqYW"

  /// `Base64.getUrlEncoder().withoutPadding()`.
  private func service(_ json: String) -> String {
    Data(json.utf8).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// A thread DID in did-peer 0.7.5's encoding (`create_peer_did`): `.V`/`.E` plus the multibase
  /// key, then `.S` plus unpadded base64url of the short service, whose routing key is the
  /// mediator's full DID (hundreds of characters, which is what makes the DID long).
  private var minted: String {
    "did:peer:2.\(Self.pairwiseKeys).S"
      + service(
        #"{"t":"dm","s":{"uri":"https://mediator.example.org","a":["didcomm/v2"],"r":["\#(Self.mediatorDID)"]}}"#
      )
  }

  @Test("accepts an Android pairwise DID from the test fixtures")
  func acceptsAPairwiseDID() {
    #expect(PeerDID.isWellFormed("did:peer:2.\(Self.pairwiseKeys)"))
  }

  @Test("accepts a thread DID in did-peer's encoding routed through the mediator")
  func acceptsAMintedThreadDID() {
    #expect(PeerDID.isWellFormed(Self.mediatorDID))
    #expect(minted.contains(".SeyJ"))
    let length = minted.utf8.count
    #expect((300...PeerDID.maxCharacters).contains(length), "length \(length)")
    #expect(PeerDID.isWellFormed(minted))
  }

  @Test("refuses the malformed cases")
  func refusesTheMalformedCases() {
    let bad = [
      "did:key:z6Mkabc",
      "did:peer:0z6Mkabc",
      "did:peer:2",
      "did:peer:2.Xz6LSabc",
      "did:peer:2.Ez6LS0OIl",
      "did:peer:2.Ez6LSabc xyz",
      "did:peer:2.Vz6MkhhbR6xu5hBbrFzSdwbUJ9Dn9bkTaL8n6fNPKKXbAkqYW",
      "did:peer:2.Ez6LSabc.S",
      "did:peer:2.Ez6LSabc.Sabc+/=",
      "did:peer:2.Ez6LS" + String(repeating: "a", count: 2_048),
      "",
    ]
    for did in bad {
      #expect(!PeerDID.isWellFormed(did), "\(did)")
    }
  }

  // MARK: - iOS only: what a regex would have got wrong

  @Test("refuses a valid DID followed by a line ending, which `$` would let through")
  func refusesATrailingLineEnding() {
    let did = "did:peer:2.\(Self.pairwiseKeys)"
    #expect(PeerDID.isWellFormed(did))
    for ending in ["\n", "\r\n", "\r", "\u{2028}"] {
      #expect(!PeerDID.isWellFormed(did + ending), "\(Array(ending.utf8))")
    }
  }

  @Test("refuses a DID with a character outside ASCII")
  func refusesNonASCII() {
    let did = "did:peer:2.\(Self.pairwiseKeys)"
    #expect(!PeerDID.isWellFormed(did + ".Sabcé"))
    #expect(!PeerDID.isWellFormed("did:peer:2.Ez6LSabcé"))
    // A combining mark after a valid last character is one grapheme to Swift's `Regex`
    #expect(!PeerDID.isWellFormed(did + "\u{301}"))
  }

  @Test("accepts a DID of exactly 2048 characters and refuses one of 2049")
  func boundsTheLength() {
    let prefix = "did:peer:2.Ez6LS"
    let exact = prefix + String(repeating: "a", count: PeerDID.maxCharacters - prefix.utf8.count)
    #expect(exact.utf8.count == 2_048)
    #expect(PeerDID.isWellFormed(exact))
    #expect(!PeerDID.isWellFormed(exact + "a"))
  }

  @Test("needs a key-agreement element, in any position, and refuses an empty element")
  func needsKeyAgreement() {
    #expect(PeerDID.isWellFormed("did:peer:2.Vz6Mkabc.Ez6LSabc"))
    #expect(PeerDID.isWellFormed("did:peer:2.Az6Mkabc.Ez6LSabc.Sabc"))
    #expect(!PeerDID.isWellFormed("did:peer:2.Vz6Mkabc.Az6Mkabc.Sabc"))
    #expect(!PeerDID.isWellFormed("did:peer:2..Ez6LSabc"))
    #expect(!PeerDID.isWellFormed("did:peer:2.Ez"))
    #expect(!PeerDID.isWellFormed("did:peer:2.E"))
    #expect(!PeerDID.isWellFormed("did:peer:2.Ez6LSabc."))
    #expect(!PeerDID.isWellFormed("did:peer:2Ez6LSabc"))
  }
}
