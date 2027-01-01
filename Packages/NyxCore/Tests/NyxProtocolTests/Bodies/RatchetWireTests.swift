import CryptoKit
import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The ratchet's wire shapes against what nyx-android's `RatchetWire`, `PeerBundle` and
/// `InboundChannel` write and read, typed as literals from that code: nothing here is computed by
/// the code under test. nyx-android's `TEST_PEER_BUNDLE` is 32 bytes of 1 and 32 bytes of 2.
struct RatchetWireTests {
  static let kem = Data((0..<1184).map { UInt8(truncatingIfNeeded: $0 &* 7) })
  static let bundle = PeerBundle(
    ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32), kem: kem, caps: 0xA5)
  static let encodedOnes = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"
  static let encodedTwos = "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI"
  static let encodedKem = Base64Url.encode(kem)
  /// The `rk` text of `bundle`: the four members, `caps` a plain JSON integer.
  static let rkText =
    #"{"ik":"\#(encodedOnes)","otk":"\#(encodedTwos)","kem":"\#(encodedKem)","caps":165}"#

  // MARK: - PeerBundle

  @Test("a bundle's rk holds its three keys as unpadded URL-safe base64 and caps as an integer")
  func bundleEncoding() {
    #expect(Self.encodedOnes.count == 43)
    #expect(Self.encodedKem.count == 1579)
    #expect(Self.bundle.encoded().compactText == Self.rkText)
  }

  @Test("a bundle round-trips through its rk, caps 0xA5 included")
  func bundleRoundTrip() throws {
    let rk = JSONValue.object(try JSONObject.parseStrict(Self.rkText))
    #expect(PeerBundle.decode(rk: rk) == Self.bundle)
    #expect(PeerBundle.decode(rk: rk)?.caps == 0xA5)
  }

  @Test("an rk that is not a whole canonical bundle is no bundle")
  func malformedRk() throws {
    let good = try JSONObject.parseStrict(Self.rkText)
    func edited(_ name: String, _ value: JSONValue?) -> JSONValue {
      var object = good
      object[name] = value
      return .object(object)
    }
    let refused: [(String, JSONValue?)] = [
      ("no rk", nil), ("not an object", .string("x")),
      ("version 1, no kem", edited("kem", nil)),
      ("no caps", edited("caps", nil)),
      ("caps over a byte", edited("caps", .integer(256))),
      ("negative caps", edited("caps", .integer(-1))),
      ("fractional caps", edited("caps", .double(0.5))),
      ("caps that is a whole fraction", edited("caps", .double(1.0))),
      ("caps as a boolean", edited("caps", .bool(true))),
      ("caps as text", edited("caps", .string("0"))),
      ("short kem", edited("kem", .string(Base64Url.encode(Data(count: 1183))))),
      ("long kem", edited("kem", .string(Base64Url.encode(Data(count: 1185))))),
      ("padded kem", edited("kem", .string(Self.kem.base64EncodedString()))),
      ("short ik", edited("ik", .string(Base64Url.encode(Data(count: 31))))),
      ("short otk", edited("otk", .string("short"))),
      ("ik not text", edited("ik", .integer(7))),
    ]

    #expect(PeerBundle.decode(rk: edited("ik", good["ik"])) != nil)
    for (name, rk) in refused { #expect(PeerBundle.decode(rk: rk) == nil, "\(name)") }
  }

  @Test("a bundle's description shows no key")
  func bundleDescription() {
    #expect(Self.bundle.description == "PeerBundle([REDACTED])")
    #expect(!"\(Self.bundle)".contains(Self.encodedOnes))
    #expect(Self.bundle.inviteKeys().description == "InviteKeys([REDACTED])")
  }

  // MARK: - InviteKeys

  @Test("a code's keys are the bundle's but for kem, whose SHA-256 stands in as kh")
  func inviteKeysRoundTrip() throws {
    let keys = Self.bundle.inviteKeys()

    #expect(keys.kh == Data(SHA256.hash(data: Self.kem)))
    #expect(keys.caps == 0xA5)
    #expect(InviteKeys.decode(keys.encoded()) == keys)
    #expect(keys.encoded().has("kem") == false)
    // The whole text of a code reads the same, and carries no kem
    let code = #"{"did":"did:peer:2.Ez","rk":\#(keys.encoded().compactText)}"#
    #expect(InviteKeys.decode(code: code) == keys)
  }

  @Test("a fetched key opens the invite keys only when it is the one the code names")
  func inviteKeysCheckTheFetchedKey() {
    let keys = Self.bundle.inviteKeys()
    var flipped = Self.kem
    flipped[0] ^= 1

    #expect(keys.bundle(with: Self.kem) == Self.bundle)
    #expect(keys.bundle(with: flipped) == nil)
    #expect(keys.bundle(with: Self.kem.prefix(1183)) == nil)
    #expect(keys.bundle(with: nil) == nil)
    // Another bundle's key, or a byte that is not the bundle's, is not the same bundle
    #expect(keys.bundle(with: Data(repeating: 3, count: 1184)) == nil)
  }

  @Test("an rk of a code holds a fingerprint and no kem")
  func inviteKeysRefusals() throws {
    let code = try JSONObject.parseStrict(Self.bundle.inviteKeys().encoded().compactText)
    func edited(_ change: (inout JSONObject) -> Void) -> JSONObject {
      var object = code
      change(&object)
      return object
    }
    let refused: [(String, JSONObject?)] = [
      ("nothing", nil),
      // A whole bundle has no kh
      ("a whole bundle", Self.bundle.encoded()),
      // An object with both is not one a peer of ours writes
      ("kem and kh", edited { $0["kem"] = .string(Self.encodedKem) }),
      ("no kh", edited { $0["kh"] = nil }),
      ("short kh", edited { $0["kh"] = .string("AQEB") }),
      ("no caps", edited { $0["caps"] = nil }),
      ("caps as text", edited { $0["caps"] = .string("1") }),
    ]

    #expect(InviteKeys.decode(code) != nil)
    for (name, rk) in refused { #expect(InviteKeys.decode(rk) == nil, "\(name)") }
  }

  @Test(
    "a code whose caps is not a plain decimal integer is refused as text",
    arguments: ["0x10", "010", "1.0", "1e1", "\"1\"", "true", "+1", "256", "-1", "'1'"])
  func inviteKeysCapsAsText(caps: String) {
    let keys = Self.bundle.inviteKeys()
    let code =
      #"{"rk":{"ik":"\#(Base64Url.encode(keys.ik))","otk":"\#(Base64Url.encode(keys.otk))","caps":\#(caps),"kh":"\#(Base64Url.encode(keys.kh))"}}"#

    #expect(InviteKeys.decode(code: code) == nil)
    #expect(InviteKeys.decode(code: code.replacingOccurrences(of: caps, with: "165")) == keys)
  }

  @Test("the v3 vector's bundle has the kh the vector records")
  func vectorKh() throws {
    let data = try Fixtures.data("ratchet-v3.json")
    let vector = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    func bytes(_ name: String) throws -> Data {
      let text = try #require(vector[name] as? String)
      return try #require(Data(base64Encoded: text))
    }
    let kem = try bytes("bob_kem")
    let caps = try #require(vector["bob_caps"] as? Int)
    let bundle = PeerBundle(
      ik: try bytes("bob_ik"), otk: try bytes("bob_otk"), kem: kem, caps: UInt8(caps))

    #expect(PeerBundle.kemHash(kem) == (try bytes("kh")))
    #expect(bundle.inviteKeys().kh == (try bytes("kh")))
    #expect(PeerBundle.decode(rk: .object(bundle.encoded())) == bundle)
    #expect(bundle.inviteKeys().bundle(with: kem) == bundle)
  }

  // MARK: - RatchetWire

  @Test("the inner message that says adm is the shared vector, and only a JSON true counts")
  func innerAdm() throws {
    let data = try Fixtures.data("group_handover_fixture.json")
    let vector = try #require(
      try JSONObject(parsing: String(decoding: data, as: UTF8.self)).optJSONObject("inner_adm"))
    let type = vector.optString("type")
    let id = vector.optString("id")
    let body = vector.optString("body")
    let createdTime = vector.optLong("created_time")

    let ours = RatchetWire.innerBytes(
      id: id, type: type, body: body, createdTime: createdTime, adm: true)
    let plain = RatchetWire.innerBytes(id: id, type: type, body: body, createdTime: createdTime)

    #expect(try JSONObject(parsing: String(decoding: ours, as: UTF8.self)) == vector)
    #expect(RatchetWire.parseInner(ours)?.adm == true)
    #expect(!String(decoding: plain, as: UTF8.self).contains("adm"))
    #expect(RatchetWire.parseInner(plain)?.adm == false)
    let text = String(decoding: ours, as: UTF8.self)
    let worded = text.replacingOccurrences(of: #""adm":true"#, with: #""adm":"true""#)
    #expect(RatchetWire.parseInner(Data(worded.utf8))?.adm == false)
  }

  @Test(
    "the outer body is {v: 1, ct} with the ciphertext as padded base64, its slash escaped as org.json writes it"
  )
  func outerBody() {
    let body = RatchetWire.outerBody(Data([0xFB, 0xFF, 0x00, 0x01]))

    #expect(body == #"{"v":1,"ct":"+\/8AAQ=="}"#)
    #expect(RatchetWire.ct(ofOuterBody: body) == Data([0xFB, 0xFF, 0x00, 0x01]))
  }

  @Test(
    "an outer body that is not {v: 1, ct: <base64>} carries no ciphertext",
    arguments: [
      "", "not json", #"{"v":2,"ct":"AAAA"}"#, #"{"ct":"AAAA"}"#, #"{"v":1}"#,
      #"{"v":1,"ct":""}"#, #"{"v":1,"ct":"@@@@"}"#, #"{"v":1,"ct":"AA\nAA"}"#,
    ])
  func malformedOuterBody(body: String) {
    #expect(RatchetWire.ct(ofOuterBody: body) == nil)
  }

  @Test("an outer body may leave its padding off, as the JDK's decoder reads it")
  func unpaddedCiphertext() {
    #expect(
      RatchetWire.ct(ofOuterBody: #"{"v":1,"ct":"+/8AAQ"}"#) == Data([0xFB, 0xFF, 0x00, 0x01]))
  }

  @Test(
    "the inner message is {id, type, body, created_time} with slashes escaped, as org.json writes it"
  )
  func innerBytes() {
    let bytes = RatchetWire.innerBytes(
      id: "m-1", type: "https://example.org/protocols/basic/1.0/message", body: "hi",
      createdTime: 1_750_000_000_123)

    #expect(
      String(decoding: bytes, as: UTF8.self)
        == #"{"id":"m-1","type":"https:\/\/example.org\/protocols\/basic\/1.0\/message","body":"hi","created_time":1750000000123}"#
    )
  }

  @Test("a resend's inner message carries sent_at after created_time, and none carries none")
  func innerBytesWithSentAt() throws {
    let type = "https://example.org/protocols/basic/1.0/message"
    let resend = RatchetWire.innerBytes(
      id: "m-1", type: type, body: "hi", createdTime: 1_750_000_000_123, sentAt: 1_700_000_000_000)

    #expect(
      String(decoding: resend, as: UTF8.self)
        == #"{"id":"m-1","type":"https:\/\/example.org\/protocols\/basic\/1.0\/message","body":"hi","created_time":1750000000123,"sent_at":1700000000000}"#
    )
    #expect(try #require(RatchetWire.parseInner(resend)).sentAt == 1_700_000_000_000)
    let plain = RatchetWire.innerBytes(id: "m-1", type: type, body: "hi", createdTime: 5)
    #expect(!String(decoding: plain, as: UTF8.self).contains("sent_at"))
    #expect(try #require(RatchetWire.parseInner(plain)).sentAt == nil)
  }

  @Test(
    "a sent_at that is not an integer reads as none",
    arguments: [#""soon""#, "1.5e12", "true", "null", "[1]", "{}"])
  func sentAtThatIsNoTime(value: String) throws {
    let json = #"{"id":"m","type":"t","body":"b","sent_at":\#(value)}"#
    #expect(try #require(RatchetWire.parseInner(Data(json.utf8))).sentAt == nil)
  }

  @Test("the sent_at field is the one the handlers read")
  func sentAtFieldIsTheInboundOne() {
    #expect(RatchetWire.fieldSentAt == "sent_at")
    #expect(RatchetWire.fieldSentAt == InboundReceivedAt.fieldSentAt)
  }

  @Test("the inner message reads back, and ignores a from or to it carries")
  func parseInner() throws {
    let plaintext = Data(
      #"{"id":"m-1","type":"t","body":"{\"a\":1}","created_time":5,"from":"did:evil","to":["x"]}"#
        .utf8)

    let inner = try #require(RatchetWire.parseInner(plaintext))

    #expect(inner.id == "m-1")
    #expect(inner.type == "t")
    #expect(inner.body == #"{"a":1}"#)
    #expect(inner.createdTime == 5)
    #expect(inner.description == "Inner(type=t)")
  }

  @Test("an inner message with no created_time reads as none")
  func parseInnerWithoutTime() throws {
    let inner = try #require(RatchetWire.parseInner(Data(#"{"id":"m","type":"t","body":""}"#.utf8)))
    #expect(inner.createdTime == nil)
  }

  @Test(
    "an inner message that breaks the id rule, names no type or has a non-text body is refused",
    arguments: [
      #"{"id":"","type":"t","body":"b"}"#, #"{"id":"has space","type":"t","body":"b"}"#,
      #"{"id":"\#(String(repeating: "a", count: 129))","type":"t","body":"b"}"#,
      #"{"id":"m","type":"","body":"b"}"#, #"{"id":"m","body":"b"}"#,
      #"{"id":"m","type":"t","body":{"a":1}}"#, #"{"id":"m","type":"t"}"#, "[]", "not json",
    ])
  func malformedInner(json: String) {
    #expect(RatchetWire.parseInner(Data(json.utf8)) == nil)
  }

  @Test("invalid UTF-8 is no inner message")
  func invalidUtf8() {
    #expect(RatchetWire.parseInner(Data([0xFF, 0xFE, 0x7B])) == nil)
  }

  @Test(
    "the allow-list of bare types is the init, and the whistle handshake, and the erase is bare to send only"
  )
  func bareTypes() {
    #expect(
      RatchetWire.bareTypes == [
        "https://didcomm.org/navia-ratchet/1.0/init",
        "https://didcomm.org/navia-whistle/2.0/open",
        "https://didcomm.org/navia-whistle/2.0/accept",
        "https://didcomm.org/navia-whistle/2.0/busy",
        "https://didcomm.org/navia-whistle/1.0/close",
      ])
    #expect(
      RatchetWire.bareSendTypes == [
        "https://didcomm.org/navia-ratchet/1.0/init", "https://didcomm.org/navia-whistle/2.0/open",
        "https://didcomm.org/navia-whistle/1.0/erase",
      ])
    #expect(!RatchetWire.bareTypes.contains(DIDCommType.whistleErase.rawValue))
    #expect(RatchetWire.typeMsg == "https://didcomm.org/navia-ratchet/1.0/msg")
    #expect(RatchetWire.typeHello == "https://didcomm.org/navia-ratchet/1.0/hello")
    #expect(!RatchetWire.bareTypes.contains(RatchetWire.typeMsg))
    #expect(!RatchetWire.bareTypes.contains(RatchetWire.typeHello))
    #expect(!RatchetWire.bareTypes.contains(DIDCommType.basicMessage.rawValue))
  }

  @Test("the organisation's thread-rebind is never bare, to receive or to send")
  func threadRebindIsNeverBare() {
    let type = DIDCommType.whistleThreadRebind.rawValue

    #expect(!RatchetWire.bareTypes.contains(type))
    #expect(!RatchetWire.bareSendTypes.contains(type))
  }

  @Test("an INVITE and its accept are never bare, to receive or to send")
  func inviteIsNeverBare() {
    for type in [DIDCommType.invite, .inviteAccept] {
      #expect(!RatchetWire.bareTypes.contains(type.rawValue), "\(type)")
      #expect(!RatchetWire.bareSendTypes.contains(type.rawValue), "\(type)")
    }
  }

  @Test("no control frame is a bare type, to receive or to send")
  func controlFramesAreNeverBare() {
    let controlTypes: [DIDCommType] = [
      .chatTimer, .reaction, .messageEdit, .messageDelete, .chatDelete, .contactConfirm, .profile,
      .groupInfo,
    ]

    for type in controlTypes {
      #expect(!RatchetWire.bareTypes.contains(type.rawValue), "\(type)")
      #expect(!RatchetWire.bareSendTypes.contains(type.rawValue), "\(type)")
    }
  }

  // MARK: - InboundChannel

  @Test("the handler document names its channel and, for a bare frame, the outer created_time")
  func channelOfTheDocument() throws {
    let ratchet = InboundMessageJson.build(
      id: "m", type: "t", from: "did:a", to: ["did:b"], body: "{}", receivedAt: nil,
      channel: InboundChannel.ratchet)
    let bare = InboundMessageJson.build(
      id: "m", type: "t", from: "did:a", to: ["did:b"], body: "{}", receivedAt: nil,
      channel: InboundChannel.bare, createdTime: 1_750_000_000)
    let plain = InboundMessageJson.build(
      id: "m", type: "t", from: "did:a", to: ["did:b"], body: "{}")

    #expect(InboundChannel.isRatchet(ratchet))
    #expect(!InboundChannel.isBare(ratchet))
    #expect(InboundChannel.createdTime(of: ratchet) == nil)
    #expect(InboundChannel.isBare(bare))
    #expect(!InboundChannel.isRatchet(bare))
    #expect(InboundChannel.createdTime(of: bare) == 1_750_000_000)
    #expect(!InboundChannel.isBare(plain) && !InboundChannel.isRatchet(plain))
    #expect(plain.has(InboundChannel.fieldChannel) == false)
  }

  @Test("a body that names a channel cannot set the document's")
  func aBodyCannotNameTheChannel() throws {
    let document = InboundMessageJson.build(
      id: "m", type: "t", from: "did:a", to: ["did:b"],
      body: #"{"channel":"ratchet","created_time":9}"#,
      channel: InboundChannel.bare, createdTime: 7)

    #expect(InboundChannel.isBare(document))
    #expect(InboundChannel.createdTime(of: document) == 7)
  }

  // MARK: - Bodies that carry an rk

  @Test("a group invite writes rk between invitee and admin_did, as GroupRepositoryImpl does")
  func groupInviteCarriesTheBundle() throws {
    let invite = GroupInviteBody(
      groupId: "g", inviterGroupDid: "did:i", nonce: "n", groupName: "G", inviterName: "A",
      invitee: "did:p", adminDid: "did:c", bundle: Self.bundle)

    let text = invite.encoded().compactText

    #expect(
      text
        == #"{"group_id":"g","did":"did:i","nonce":"n","group_name":"G","inviter_name":"A","invitee":"did:p","rk":\#(Self.rkText),"admin_did":"did:c"}"#
    )
    let decoded = try #require(
      GroupInviteBody.decode(.object(try JSONObject.parseStrict(text))))
    #expect(decoded.bundle == Self.bundle)
  }

  @Test("a group invite with no rk, or a malformed one, reads with no bundle")
  func groupInviteWithoutTheBundle() throws {
    let bare: JSONValue = ["group_id": "g", "did": "did:i", "nonce": "n"]
    let broken: JSONValue = [
      "group_id": "g", "did": "did:i", "nonce": "n",
      "rk": .object(JSONObject(["ik": .string("x"), "otk": .string("y")])),
    ]

    #expect(GroupInviteBody.decode(bare)?.bundle == nil)
    #expect(GroupInviteBody.decode(broken)?.bundle == nil)
  }

  @Test("a whistle accept reads the thread DID's rk")
  func whistleAcceptCarriesTheBundle() throws {
    let body = try JSONObject.parseStrict(
      #"{"nonce":"n","org_id":"o","thread_did":"did:t","rk":\#(Self.rkText)}"#
    )
    let missing = try JSONObject.parseStrict(#"{"nonce":"n","org_id":"o","thread_did":"did:t"}"#)

    #expect(WhistleAcceptBody.decode(.object(body))?.bundle == Self.bundle)
    #expect(WhistleAcceptBody.decode(.object(missing))?.bundle == nil)
  }

  // MARK: - Devices

  @Test("the tag of the device list a sender used rides in the inner message and reads back")
  func dlRoundTrip() throws {
    let bytes = RatchetWire.innerBytes(
      id: "m-1", type: "t", body: "b", createdTime: 1, dl: "Mis1xoE18FI")

    #expect(RatchetWire.parseInner(bytes)?.dl == "Mis1xoE18FI")
    #expect(
      RatchetWire.parseInner(
        RatchetWire.innerBytes(id: "m-1", type: "t", body: "b", createdTime: 1))?.dl == nil)
  }

  @Test("a dl that is not 8 bytes of base64url is ignored, and the message still reads")
  func malformedDlIsIgnored() throws {
    let bytes = RatchetWire.innerBytes(id: "m-1", type: "t", body: "b", createdTime: 1, dl: "short")

    let inner = try #require(RatchetWire.parseInner(bytes))

    #expect(inner.dl == nil)
    #expect(inner.id == "m-1")
  }

  @Test("an outer body carries the signed list of a linked device beside the ciphertext")
  func outerBodyCarriesTheList() throws {
    let ct = Data([7, 7])
    let list = Data([1, 2, 3, 4])

    let body = RatchetWire.outerBody(ct, devices: list)

    #expect(RatchetWire.devices(ofOuterBody: body) == list)
    #expect(RatchetWire.ct(ofOuterBody: body) == ct)
    #expect(RatchetWire.devices(ofOuterBody: RatchetWire.outerBody(ct)) == nil)
  }
}
