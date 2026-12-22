import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// `InviteLinkCodec`: the port of nyx-android's `InviteLinkCodecTest`, case for case, under its
/// names. Its realistic invite takes the mediator DID of the fixture there (`MEDIATOR_DID`,
/// d4c2496), not the build's.
///
/// The cases after Android's pin what Android's `java.net.URI` does with the link, as a JDK 17
/// `java.net.URI` and `Base64.getUrlDecoder()` answered each literal below (the codec's own
/// `decode`, less its JSON check, run on a JVM): the same vectors, spelled out, decide `decode`'s
/// refusals, never a copy of its own rules. The links of `AndroidLinks` were made by the Kotlin
/// codec's `encode`.
struct InviteLinkCodecTests {
  static let qr =
    #"{"did":"did:peer:2.EzScannedContact","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Bojana"}"#

  /// The mediator DID of nyx-android's `PeerDidTest.MEDIATOR_DID`: a V key, an E key, then a
  /// DIDComm service.
  static let mediatorDid =
    "did:peer:2.Vz6MkhhbR6xu5hBbrFzSdwbUJ9Dn9bkTaL8n6fNPKKXbAkqYW.Ez6LSghwSE437wnDE1pt3X6hVDUQzSjsHzinpX3XFvMjRJ9u3.SeyJ0IjoiZG0iLCJzIjp7InVyaSI6Imh0dHBzOi8vbWVkaWF0b3Iubnl4Y2hhdC5jbyIsImEiOlsiZGlkY29tbS92MiJdfX0"

  static let host = InviteLinkCodec.inviteHost

  func link(_ payload: String, host: String = host, path: String = "/i") -> String {
    "https://\(host)\(path)#\(payload)"
  }

  func b64(_ text: String) -> String {
    Base64Url.encode(Data(text.utf8))
  }

  @Test("a real-size code with the keys and the kem fingerprint is a fragment of 892 characters")
  func realSizeCode() throws {
    let did = "did:peer:2.Ez6LS" + String(repeating: "a", count: 414)
    let bundle = PeerBundle(
      ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
      kem: Data(repeating: 3, count: 1184), caps: 0)
    let keys = try #require(bundle.inviteKeys().encoded().serialized())
    let code =
      #"{"did":"\#(did)","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Bojana","rk":\#(keys)}"#

    let url = InviteLinkCodec.encode(code)

    #expect(url.split(separator: "#").last?.count == 892)
    #expect(InviteLinkCodec.decode(url) == code)
  }

  @Test("a link round-trips to the exact QR payload")
  func roundTrips() {
    let url = InviteLinkCodec.encode(Self.qr)

    #expect(url.hasPrefix("https://\(Self.host)/i#"))
    #expect(InviteLinkCodec.decode(url) == Self.qr)
  }

  @Test("another host or path is refused")
  func refusesAnotherHostOrPath() {
    let payload = b64(Self.qr)
    #expect(InviteLinkCodec.decode(link(payload, host: "evil.example")) == nil)
    #expect(InviteLinkCodec.decode(link(payload, host: "\(Self.host).evil.example")) == nil)
    #expect(InviteLinkCodec.decode(link(payload, path: "/x")) == nil)
    #expect(InviteLinkCodec.decode(link(payload, path: "/i/extra")) == nil)
    #expect(InviteLinkCodec.decode(link(payload, path: "/ignore")) == nil)
    #expect(InviteLinkCodec.decode("http://\(Self.host)/i#\(payload)") == nil)
    #expect(InviteLinkCodec.decode("https://user@\(Self.host)/i#\(payload)") == nil)
    #expect(InviteLinkCodec.decode("https://\(Self.host):8443/i#\(payload)") == nil)
  }

  @Test("a query string is ignored")
  func ignoresTheQuery() {
    #expect(
      InviteLinkCodec.decode("https://\(Self.host)/i?fbclid=x&utm_source=y#\(b64(Self.qr))")
        == Self.qr)
  }

  @Test("a link with no fragment or an empty one is refused")
  func refusesNoFragment() {
    #expect(InviteLinkCodec.decode("https://\(Self.host)/i") == nil)
    #expect(InviteLinkCodec.decode("https://\(Self.host)/i#") == nil)
  }

  @Test("a payload that is not base64url is refused")
  func refusesNotBase64Url() {
    #expect(InviteLinkCodec.decode(link("not base64 !!")) == nil)
    #expect(InviteLinkCodec.decode(link("a+b/c=")) == nil)
  }

  @Test("a fragment over 4096 characters is refused")
  func refusesALongFragment() {
    let longest = String(repeating: "A", count: InviteLinkCodec.maxFragmentLength + 1)
    #expect(InviteLinkCodec.decode(link(longest)) == nil)
  }

  @Test("a payload that is not JSON or lacks a string field is refused")
  func refusesNotAnInvite() {
    #expect(InviteLinkCodec.decode(link(b64("hello"))) == nil)
    #expect(InviteLinkCodec.decode(link(b64(#"{"did":"d","nonce":"n"}"#))) == nil)
    #expect(InviteLinkCodec.decode(link(b64(#"{"did":"d","nonce":"n","name":5}"#))) == nil)
    #expect(InviteLinkCodec.decode(link(b64(#"{"did":"d","nonce":null,"name":"x"}"#))) == nil)
    #expect(InviteLinkCodec.decode("") == nil)
    #expect(InviteLinkCodec.decode("\u{0}  ::") == nil)
  }

  @Test("a realistic invite, with a pairwise did the size of a real one, round-trips")
  func roundTripsARealisticInvite() {
    // A did:peer:2 with an authentication key, an agreement key and a DIDComm service whose
    // routing key is the mediator's own did, as the app builds them.
    let key = "z6Mk" + String(repeating: "q", count: 44)
    let service =
      #"{"t":"dm","s":{"uri":"https://mediator.nyxchat.co","a":["didcomm/v2"],"r":["\#(Self.mediatorDid)"]}}"#
    let did = "did:peer:2.Ez\(key).Vz\(key).S\(b64(service))"
    let json =
      #"{"did":"\#(did)","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"\#(String(repeating: "N", count: 64))"}"#

    let url = InviteLinkCodec.encode(json)

    #expect((600...1300).contains(json.utf16.count), "invite is \(json.utf16.count) characters")
    #expect(url.utf16.count <= InviteLinkCodec.maxFragmentLength, "\(url.utf16.count) characters")
    #expect(InviteLinkCodec.decode(url) == json)
  }
}

/// Links the Kotlin codec made, decoded here: the oracle for `encode` and `decode` that no Swift
/// code of this module produced.
struct InviteLinkCodecAndroidLinkTests {
  /// `InviteLinkCodec.encode(qr)` of `InviteLinkCodecTests.qr`, run on a JVM.
  static let scannedContactLink =
    "https://invite.nyxchat.co/i#eyJkaWQiOiJkaWQ6cGVlcjoyLkV6U2Nhbm5lZENvbnRhY3QiLCJub25jZSI6IjlmODZkMDgxODg0YzdkNjU5YTJmZWFhMGM1NWFkMDE1IiwibmFtZSI6IkJvamFuYSJ9"

  /// The realistic invite of `roundTripsARealisticInvite`: 624 characters of JSON in an 860
  /// character link.
  static let realisticLink =
    "https://invite.nyxchat.co/i#eyJkaWQiOiJkaWQ6cGVlcjoyLkV6ejZNa3FxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxLlZ6ejZNa3FxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxcXFxLlNleUowSWpvaVpHMGlMQ0p6SWpwN0luVnlhU0k2SW1oMGRIQnpPaTh2YldWa2FXRjBiM0l1Ym5sNFkyaGhkQzVqYnlJc0ltRWlPbHNpWkdsa1kyOXRiUzkyTWlKZExDSnlJanBiSW1ScFpEcHdaV1Z5T2pJdVZubzJUV3RvYUdKU05uaDFOV2hDWW5KR2VsTmtkMkpWU2psRWJqbGlhMVJoVERodU5tWk9VRXRMV0dKQmEzRlpWeTVGZWpaTVUyZG9kMU5GTkRNM2QyNUVSVEZ3ZEROWU5taFdSRlZSZWxOcWMwaDZhVzV3V0ROWVJuWk5hbEpLT1hVekxsTmxlVW93U1dwdmFWcEhNR2xNUTBwNlNXcHdOMGx1Vm5saFUwazJTVzFvTUdSSVFucFBhVGgyWWxkV2EyRlhSakJpTTBsMVltNXNORmt5YUdoa1F6VnFZbmxKYzBsdFJXbFBiSE5wV2tkc2Exa3lPWFJpVXpreVRXbEtaR1pZTUNKZGZYMCIsIm5vbmNlIjoiOWY4NmQwODE4ODRjN2Q2NTlhMmZlYWEwYzU1YWQwMTUiLCJuYW1lIjoiTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTk5OTiJ9"

  /// A name in Cyrillic, an emoji from outside the Basic Multilingual Plane and Japanese.
  static let unicodeName = "Богдан \u{1F600} 日本語"
  static let unicodeLink =
    "https://invite.nyxchat.co/i#eyJkaWQiOiJkaWQ6cGVlcjoyLkV6WiIsIm5vbmNlIjoibjEiLCJuYW1lIjoi0JHQvtCz0LTQsNC9IPCfmIAg5pel5pys6KqeIn0"

  @Test("a link the Android codec made decodes to the payload it was made from")
  func decodesAnAndroidLink() {
    #expect(
      InviteLinkCodec.decode(Self.scannedContactLink) == InviteLinkCodecTests.qr)
  }

  @Test("encode writes the link the Android codec writes, byte for byte")
  func encodesAsAndroidDoes() {
    #expect(
      InviteLinkCodec.encode(InviteLinkCodecTests.qr) == Self.scannedContactLink)
    let payload = InviteLinkCodec.decode(Self.realisticLink)
    #expect(payload?.utf16.count == 624)
    #expect(payload.map(InviteLinkCodec.encode) == Self.realisticLink)
  }

  @Test("a name with non-Latin text and an emoji survives the link both ways")
  func keepsUnicode() throws {
    let json =
      #"{"did":"did:peer:2.EzZ","nonce":"n1","name":"\#(Self.unicodeName)"}"#

    #expect(InviteLinkCodec.encode(json) == Self.unicodeLink)
    let decoded = try #require(InviteLinkCodec.decode(Self.unicodeLink))
    #expect(Array(decoded.utf8) == Array(json.utf8))
  }
}

/// What a JDK 17 `java.net.URI` made of each link, with the host, the path and the payload of
/// Android's tests: a link is taken as the Kotlin codec takes it, or refused as it refuses it.
struct InviteLinkCodecUriTests {
  static let host = "invite.nyxchat.co"
  static let qr = InviteLinkCodecTests.qr
  static let payload = Base64Url.encode(Data(qr.utf8))
  static let base = "https://\(host)/i"

  /// Links the JDK takes, each with the query it carries or none.
  @Test(
    "a link the JVM's URI parses to this host and path is taken",
    arguments: [
      "\(base)#\(payload)",
      "\(base)?#\(payload)",
      "\(base)?fbclid=x&utm_source=y#\(payload)",
      // an empty port is no port; a query holds brackets, escapes and visible non-ASCII text
      "https://\(host):/i#\(payload)",
      "\(base)?q=[1]#\(payload)",
      "\(base)?q=%41%e2%82%ac#\(payload)",
      "\(base)?q=\u{E9}\u{1F600}#\(payload)",
    ])
  func takesALink(link: String) {
    #expect(InviteLinkCodec.decode(link) == Self.qr)
  }

  /// Links the JDK's URI refuses outright, or parses to another scheme, host, port, user, path or
  /// no fragment.
  @Test(
    "a link the JVM's URI refuses or parses to anything else is refused",
    arguments: [
      // the query's characters: no-break space, a C1 control, a line separator, a space, a
      // malformed escape, a backslash and a second #
      "\(base)?q=\u{A0}#\(payload)",
      "\(base)?q=\u{85}#\(payload)",
      "\(base)?q=\u{2028}#\(payload)",
      "\(base)?q=a b#\(payload)",
      "\(base)?q=%zz#\(payload)",
      "\(base)?q=a\\b#\(payload)",
      "\(base)?q=a#\(payload)#x",
      // scheme and host: case is kept, a dot or a port or a user changes the authority
      "HTTPS://\(host)/i#\(payload)",
      "http://\(host)/i#\(payload)",
      "https://Invite.nyxchat.co/i#\(payload)",
      "https://\(host)./i#\(payload)",
      "https://\(host):443/i#\(payload)",
      "https://\(host):0/i#\(payload)",
      "https://user@\(host)/i#\(payload)",
      "https://@\(host)/i#\(payload)",
      "https://evil.example/i#\(payload)",
      "https://\(host).evil.example/i#\(payload)",
      "https://evil.\(host)/i#\(payload)",
      "https://\(host)@evil.example/i#\(payload)",
      "https://evil.example/\(host)/i#\(payload)",
      "https:/i#\(payload)",
      "https:\(host)/i#\(payload)",
      "\(host)/i#\(payload)",
      // the path is the raw path, exactly /i
      "https://\(host)/x#\(payload)",
      "https://\(host)/i/#\(payload)",
      "https://\(host)/i/extra#\(payload)",
      "https://\(host)/ignore#\(payload)",
      "https://\(host)/I#\(payload)",
      "https://\(host)/%69#\(payload)",
      "https://\(host)#\(payload)",
      "https://\(host)/./i#\(payload)",
      "https://\(host)/i;x=1#\(payload)",
      "https://\(host)/i\t#\(payload)",
      // the fragment
      base,
      "\(base)#",
      "\(base)#\(payload)==",
      "\(base)#a+b/c=",
      "\(base)#%41%41",
      "\(base)#%%%",
      "\(base)#A",
      "\(base)#\(payload.prefix(8)) \(payload.dropFirst(8))",
      "\(base)#\(payload.prefix(8))\u{E9}\(payload.dropFirst(8))",
    ])
  func refusesALink(link: String) {
    #expect(InviteLinkCodec.decode(link) == nil)
  }

  @Test("the JDK's base64 decoder takes padding and ignores the last character's spare bits")
  func takesPaddingAndSpareBits() {
    // Padded, with a payload the JSON check refuses: the decoder's answer is what the vectors pin,
    // through a payload that is an invite
    let padded = Data((Self.qr + "!").utf8).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    #expect(padded.hasSuffix("="))
    #expect(InviteLinkCodec.decode("\(Self.base)#\(padded)") == Self.qr + "!")
    // `Zh` decodes as `Zg` does; neither is an invite
    #expect(InviteLinkCodec.decode("\(Self.base)#Zh") == nil)
  }

  @Test("a link is bounded: 4096 characters of fragment, and 4352 of everything")
  func boundsTheLink() {
    let longest = String(repeating: "A", count: InviteLinkCodec.maxFragmentLength)
    // 4096 characters of base64url are 3072 NULs, no invite; the bound is checked by what it
    // refuses first
    #expect(InviteLinkCodec.decode("\(Self.base)#\(longest)A") == nil)
    let padding = String(repeating: "a", count: 300)
    #expect("\(Self.base)?\(padding)#\(longest)".utf16.count > 4352)
    #expect(InviteLinkCodec.decode("\(Self.base)?\(padding)#\(longest)") == nil)
  }

  @Test("a bound that holds with the longest invite a real name makes")
  func takesTheLongestRealInvite() {
    // A payload whose fragment is exactly 4096 characters: 3072 bytes of JSON
    let filler = String(repeating: "x", count: 3072 - Self.qr.utf8.count - 9)
    let json = String(Self.qr.dropLast()) + #","pad":"\#(filler)"}"#
    #expect(json.utf8.count == 3072)
    let url = InviteLinkCodec.encode(json)
    #expect(url.count == Self.base.count + 1 + InviteLinkCodec.maxFragmentLength)
    #expect(InviteLinkCodec.decode(url) == json)
    #expect(InviteLinkCodec.decode(url + "A") == nil)
  }

  @Test("text that is not an invite never throws, whatever it holds")
  func neverThrows() {
    for text in [
      "", "https://", "https:", "#", "?", "https://\(Self.host)/i#\u{0}", "\u{1F600}",
      String(repeating: "%", count: 5000),
      "https://\(Self.host)/i#" + String(repeating: "#", count: 10),
    ] {
      #expect(InviteLinkCodec.decode(text) == nil)
    }
  }
}
