import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The control frames against `control_frames_fixture.json`, the vectors nyx-android's reference
/// script writes and the SPA reads too (`docs/protocols/whistles.md`, "Messages, receipts and the
/// ratchet"): each frame body is read as the fixture says a receiver reads it, and written back to
/// the bytes it came in as. `message-edit` is read by NyxDomain (`MessageEditBodyTests`), whose
/// `MessageText` limits its rule needs.
@Suite
struct ControlFramesFixtureTests {
  /// What `frames` holds for each type NyxProtocol reads.
  private static let protocolTypes: [DIDCommType] = [
    .chatTimer, .reaction, .messageDelete, .contactConfirm, .pin,
  ]

  /// The frames whose valid body is not the one a receiver writes back: the receiver drops what
  /// it does not read, so what it reads is shorter than what came in.
  private static let normalised: Set<String> = [
    "reaction removal by an empty emoji",
    "unpin ignores an until",
    "pin ignores extra fields",
    "message-delete 101 ids reads the first 100",
    "message-delete duplicates collapse",
    "message-delete the cap is taken before duplicates collapse",
    "message-delete an invalid id is skipped",
    "message-delete invalid ids do not count against the cap",
    "message-delete a number is skipped",
  ]

  /// What a receiver reads of `body` as the frame of `type`, written as the body it would send.
  private func canonical(_ type: DIDCommType, _ body: JSONObject) -> JSONObject? {
    let value = JSONValue.object(body)
    switch type {
    case .chatTimer: return ChatTimerCodec.ofFrame(value).map(ChatTimerCodec.toJSON)
    case .reaction: return ReactionBody.decode(value)?.encoded()
    case .messageDelete: return MessageDeleteBody.decode(value)?.encoded()
    case .contactConfirm: return ContactConfirmBody.decode(value)?.encoded()
    case .pin: return PinBody.decode(value)?.encoded()
    default: return nil
    }
  }

  /// The members of a pin as the fixture lists what Android reads: an unpin has an `until` of 0,
  /// where the wire and `PinBody` carry none.
  private func readPin(_ body: JSONObject) -> JSONObject? {
    guard let pin = PinBody.decode(.object(body)) else { return nil }
    var json = JSONObject()
    json.put("id", pin.targetId)
    json.put("from", pin.targetSender)
    json.put("pin", pin.until != nil)
    json.put("until", pin.until ?? 0)
    json.put("at", pin.at)
    return json
  }

  @Test("the fixture is the file the whistles protocol pins, and PROVENANCE.md records its bytes")
  func fixtureIsPinned() throws {
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    let row = try #require(
      provenance.split(separator: "\n").first { $0.hasPrefix("| `control_frames_fixture.json` |") })
    let recorded = try #require(row.split(separator: "`").dropLast().last)

    #expect(try ControlFramesFixture.sha256() == ControlFramesFixture.pinnedSha256)
    #expect(String(recorded) == ControlFramesFixture.pinnedSha256)
  }

  @Test("names the six control frame types by the URIs of the fixture")
  func namesTheTypes() throws {
    #expect(DIDCommType.chatTimer.rawValue == "https://didcomm.org/navia/1.0/chat-timer")
    #expect(DIDCommType.reaction.rawValue == "https://didcomm.org/navia/1.0/reaction")
    #expect(DIDCommType.messageEdit.rawValue == "https://didcomm.org/navia/1.0/message-edit")
    #expect(DIDCommType.messageDelete.rawValue == "https://didcomm.org/navia/1.0/message-delete")
    #expect(DIDCommType.contactConfirm.rawValue == "https://didcomm.org/navia/1.0/contact-confirm")
    #expect(DIDCommType.pin.rawValue == "https://didcomm.org/navia/1.0/pin")

    let known = Set(DIDCommType.allCases.map(\.rawValue))
    let fixtureTypes = Set(try ControlFramesFixture.frames().map(\.type))
    #expect(fixtureTypes.count == 6)
    #expect(fixtureTypes.isSubset(of: known))
  }

  @Test("reads each frame of the fixture as it says a receiver reads it")
  func readsEveryFrame() throws {
    let frames = try ControlFramesFixture.frames()
    var read = 0

    for frame in frames {
      let type = try #require(DIDCommType(rawValue: frame.type), "\(frame.name)")
      guard Self.protocolTypes.contains(type) else { continue }
      read += 1
      let canonical = type == .pin ? readPin(frame.body) : canonical(type, frame.body)

      if frame.isValid {
        let expect = try #require(frame.expect, "\(frame.name)")
        #expect(canonical == ControlFramesFixture.withoutNulls(expect), "\(frame.name)")
      } else {
        #expect(canonical == nil, "\(frame.name)")
        #expect(frame.expect == nil, "\(frame.name)")
      }
    }

    // 15 timer, 8 reaction, 14 delete, 4 confirm and 14 pin entries, and the 6 of message-edit are
    // NyxDomain's
    #expect(read == 55)
    #expect(frames.count == 61)
  }

  @Test("writes each frame the receiver reads back to the bytes it came in as")
  func roundTripsEveryFrameByteForByte() throws {
    var rewritten: Set<String> = []

    for frame in try ControlFramesFixture.frames() where frame.isValid {
      let type = try #require(DIDCommType(rawValue: frame.type))
      guard Self.protocolTypes.contains(type) else { continue }
      let written = try #require(canonical(type, frame.body), "\(frame.name)")

      if written.serialized() == frame.body.serialized() {
        // and read again, it is the same frame
        #expect(canonical(type, written) == written, "\(frame.name)")
      } else {
        rewritten.insert(frame.name)
      }
    }

    #expect(rewritten == Self.normalised)
  }

  @Test("ignores a member it does not know, at the top or nested, in every valid frame")
  func ignoresUnknownMembers() throws {
    var checked = 0

    for frame in try ControlFramesFixture.frames() where frame.isValid {
      let type = try #require(DIDCommType(rawValue: frame.type))
      guard Self.protocolTypes.contains(type) else { continue }
      var extended = frame.body
      extended["x_unknown"] = .integer(7)
      extended["x_nested"] = ["a": [1, "b", true]]

      #expect(canonical(type, extended) == canonical(type, frame.body), "\(frame.name)")
      checked += 1
    }

    #expect(checked == 25)
  }

  @Test("reads a chat-timer rev as a 64-bit integer from 1 to 2^53 - 1, and nothing else")
  func readsRevAs64Bit() {
    func frame(_ rev: String) -> ChatTimer? {
      let body = try? JSONObject(parsing: "{\"secs\":60,\"rev\":\(rev)}")
      return ChatTimerCodec.ofFrame(body.map(JSONValue.object))
    }

    #expect(frame("1") == ChatTimer(secs: 60, rev: 1))
    #expect(frame("2147483647") == ChatTimer(secs: 60, rev: 2_147_483_647))
    #expect(frame("2147483648") == ChatTimer(secs: 60, rev: 2_147_483_648))
    #expect(frame("4294967296") == ChatTimer(secs: 60, rev: 4_294_967_296))
    #expect(frame("9007199254740991") == ChatTimer(secs: 60, rev: ChatTimerCodec.maxRev))
    #expect(ChatTimerCodec.maxRev == (Int64(1) << 53) - 1)
    #expect(frame("9007199254740992") == nil)
    #expect(frame("9223372036854775807") == nil)
    // past Long, org.json reads a Double, which is no integer
    #expect(frame("9223372036854775808") == nil)
    #expect(frame("0") == nil)
    #expect(frame("-1") == nil)
    #expect(frame("-9223372036854775808") == nil)
    #expect(frame("1.0") == nil)
    #expect(frame("1e3") == nil)
    #expect(frame("\"1\"") == nil)
    #expect(frame("true") == nil)
    #expect(frame("null") == nil)
  }

  @Test("steps a revision by at most 1024, and cannot overflow at the end of the range")
  func boundsTheRevisionJump() {
    let current = ChatTimer(secs: 60, rev: 10)

    #expect(ChatTimerCodec.isWithinJump(ChatTimer(secs: 60, rev: 1_034), current))
    #expect(!ChatTimerCodec.isWithinJump(ChatTimer(secs: 60, rev: 1_035), current))
    #expect(ChatTimerCodec.isWithinJump(ChatTimer(secs: 60, rev: 1), current))
    let top = ChatTimer(secs: 60, rev: .max)
    #expect(ChatTimerCodec.isWithinJump(ChatTimer(secs: 60, rev: .max), top))
    #expect(ChatTimerCodec.isWithinJump(ChatTimer(secs: 60, rev: ChatTimerCodec.maxRev), top))
    #expect(ChatTimerCodec.maxRevJump == 1_024)
  }

  @Test("orders timers by revision, then the shorter non-zero lifetime, off losing a tie")
  func ordersTimers() {
    func timer(_ secs: Int, _ rev: Int64) -> ChatTimer { ChatTimer(secs: secs, rev: rev) }

    #expect(ChatTimerCodec.supersedes(timer(3_600, 4), timer(60, 3)))
    #expect(!ChatTimerCodec.supersedes(timer(60, 3), timer(3_600, 4)))
    // a tie: the shorter wins, and off loses to any
    #expect(ChatTimerCodec.supersedes(timer(60, 3), timer(3_600, 3)))
    #expect(!ChatTimerCodec.supersedes(timer(3_600, 3), timer(60, 3)))
    #expect(ChatTimerCodec.supersedes(timer(60, 3), timer(0, 3)))
    #expect(!ChatTimerCodec.supersedes(timer(0, 3), timer(60, 3)))
    // an equal pair replaces nothing, which makes a replay a no-op
    #expect(!ChatTimerCodec.supersedes(timer(60, 3), timer(60, 3)))
    #expect(!ChatTimerCodec.supersedes(timer(0, 3), timer(0, 3)))
  }

  @Test("reads the timer member of a message and of a group invite as the fixture says")
  func readsTheTimerMembers() throws {
    var read = 0

    for entry in try ControlFramesFixture.entries("message_timer") {
      let name = entry.optString("name")
      let expected = try expectedTimer(entry)
      #expect(ChatTimerCodec.ofMessage(entry.opt("member")) == expected, "\(name)")
      read += 1
    }
    for entry in try ControlFramesFixture.entries("invite_timer") {
      let name = entry.optString("name")
      let expected = try expectedTimer(entry)
      #expect(ChatTimerCodec.ofInvite(entry.opt("member")) == expected, "\(name)")
      read += 1
    }

    #expect(read == 27)
  }

  @Test("writes a timer as secs then rev, and reads it back")
  func writesATimer() throws {
    let written = ChatTimerCodec.toJSON(ChatTimer(secs: 86_400, rev: 9_007_199_254_740_991))

    #expect(written.serialized() == #"{"secs":86400,"rev":9007199254740991}"#)
    #expect(
      ChatTimerCodec.ofFrame(.object(written))
        == ChatTimer(secs: 86_400, rev: ChatTimerCodec.maxRev))
    #expect(ChatTimerCodec.choices == [0, 60, 300, 3_600, 86_400, 604_800])
    #expect(ChatTimerCodec.choices.allSatisfy { ChatTimerCodec.ofFrame(timerBody($0)) != nil })
  }

  @Test("takes the emoji the fixture's table takes and refuses the rest")
  func readsTheEmojiTable() throws {
    let emoji = try ControlFramesFixture.object("emoji")
    let valid = try #require(emoji.optJSONArray("valid"))
    let invalid = try #require(emoji.optJSONArray("invalid"))

    for index in 0..<valid.count {
      let text = try #require(valid.opt(index)?.stringValue)
      #expect(EmojiRules.isValid(text), "valid[\(index)]")
    }
    for index in 0..<invalid.count {
      let text = try #require(invalid.opt(index)?.stringValue)
      #expect(!EmojiRules.isValid(text), "invalid[\(index)]")
    }
    #expect(valid.count == 13)
    #expect(invalid.count == 15)
    #expect(!EmojiRules.isValid(""))
  }

  @Test("holds an emoji to 12 code points and 48 bytes, each bound on its own")
  func boundsTheEmoji() {
    // 12 code points of 4 bytes are exactly 48 bytes, the most both bounds allow together
    #expect(EmojiRules.isValid(String(repeating: "\u{1F44D}", count: 12)))
    #expect(!EmojiRules.isValid(String(repeating: "\u{1F44D}", count: 13)))
    // 13 code points of 3 bytes are 39 bytes: over the count, under the bytes
    #expect(!EmojiRules.isValid(String(repeating: "\u{2764}", count: 13)))
    #expect(EmojiRules.isValid(String(repeating: "\u{2764}", count: 12)))
    // a lone digit or `#` or `*` is no keycap, a keycap with its selector is
    #expect(!EmojiRules.isValid("5"))
    #expect(EmojiRules.isValid("5\u{20E3}"))
    #expect(EmojiRules.isValid("#\u{FE0F}\u{20E3}"))
    #expect(!EmojiRules.isValid("#\u{FE0F}"))
    // a code point outside every range of the table, and the replacement character a lone
    // surrogate decodes to
    #expect(!EmojiRules.isValid("\u{1FB00}"))
    #expect(!EmojiRules.isValid("\u{FFFD}"))
  }

  @Test("reads a reaction's emoji, a removal and the limits of the target as Android does")
  func readsAReaction() throws {
    let did = "did:peer:2.Ez6LSAliceKeyAgreement.Vz6MkAliceSigning"
    func body(_ members: String) -> JSONValue? {
      try? .object(JSONObject(parsing: "{\(members)}"))
    }

    let add = ReactionBody.decode(
      body("\"id\":\"m1\",\"from\":\"\(did)\",\"emoji\":\"👍\",\"at\":5"))
    #expect(add == ReactionBody(targetId: "m1", targetSender: did, emoji: "👍", at: 5))
    #expect(add?.description == "ReactionBody(removal=false)")
    // an absent, null or empty emoji removes
    for emoji in ["", ",\"emoji\":null", ",\"emoji\":\"\""] {
      let removal = ReactionBody.decode(body("\"id\":\"m1\",\"from\":\"\(did)\",\"at\":6\(emoji)"))
      #expect(removal?.emoji == nil)
      #expect(removal?.at == 6)
    }
    // a `from` over the limit of a DID, in bytes
    let longDid = String(repeating: "d", count: ReplyToCodec.maxDIDBytes + 1)
    #expect(ReactionBody.decode(body("\"id\":\"m1\",\"from\":\"\(longDid)\",\"at\":5")) == nil)
    let fitting = String(repeating: "d", count: ReplyToCodec.maxDIDBytes)
    #expect(ReactionBody.decode(body("\"id\":\"m1\",\"from\":\"\(fitting)\",\"at\":5")) != nil)
    // `at` past the 32-bit range is an `at` all the same
    #expect(
      ReactionBody.decode(body("\"id\":\"m1\",\"from\":\"\(did)\",\"at\":4294967296"))?.at
        == 4_294_967_296)
    #expect(ReactionBody.decode(nil) == nil)
    #expect(ReactionBody.decode("text") == nil)
  }

  @Test("writes a reaction's members in order and leaves the emoji out of a removal")
  func writesAReaction() {
    let add = ReactionBody(targetId: "m1", targetSender: "did:a", emoji: "👍", at: 5)
    let removal = ReactionBody(targetId: "m1", targetSender: "did:a", emoji: nil, at: 6)

    #expect(add.encoded().serialized() == #"{"id":"m1","from":"did:a","emoji":"👍","at":5}"#)
    #expect(removal.encoded().serialized() == #"{"id":"m1","from":"did:a","at":6}"#)
  }

  @Test(
    "leaves each valid reaction of the fixture as a message of its own that reads back the same")
  func leavesEveryReactionAsAFrame() throws {
    var checked = 0

    for frame in try ControlFramesFixture.frames()
    where frame.isValid && frame.type == DIDCommType.reaction.rawValue {
      let reaction = try #require(ReactionBody.decode(.object(frame.body)), "\(frame.name)")

      let sent = try JSONObject(parsing: reaction.frame(from: "did:a", to: "did:b"))

      #expect(sent.optString("type", fallback: "") == DIDCommType.reaction.rawValue)
      #expect(sent.optString("from", fallback: "") == "did:a")
      #expect(sent.optJSONArray("to")?.count == 1)
      #expect(ReactionBody.decode(sent.opt("body")) == reaction, "\(frame.name)")
      // never the id of the message it is about, or the journal would take it for that message
      #expect(sent.optString("id", fallback: "") != reaction.targetId, "\(frame.name)")
      checked += 1
    }

    #expect(checked == 3)
  }

  @Test("reads a message-delete as Android does: skip, cap at 100, then de-duplicate")
  func readsAMessageDelete() throws {
    func body(_ ids: [JSONValue]) -> JSONValue {
      .object(JSONObject(["ids": .array(JSONArray(ids))]))
    }

    // two of 100 entries are not strings, and 99 distinct ids remain among the first 100 valid
    let mixed: [JSONValue] =
      (1...105).map { .string("id-\($0)") } + [.integer(5)]
    #expect(MessageDeleteBody.decode(body(mixed))?.ids.count == 100)
    #expect(MessageDeleteBody.decode(body([.integer(5), .null, .string("a b")])) == nil)
    #expect(MessageDeleteBody.decode(body([])) == nil)
    #expect(MessageDeleteBody.decode(.object(JSONObject())) == nil)
    #expect(MessageDeleteBody.decode(["ids": "msg-1"]) == nil)
    #expect(MessageDeleteBody.decode(body(["a", "b", "a"]))?.ids == ["a", "b"])
    // ids that differ only by Unicode normalisation are not ids at all: the rule is ASCII
    #expect(MessageDeleteBody.decode(body(["e\u{301}", "\u{E9}"])) == nil)
    #expect(MessageDeleteBody(ids: ["a", "b"])?.description == "MessageDeleteBody(ids=2)")
  }

  @Test("refuses a message-delete of no ids or more than the cap, and splits a long selection")
  func boundsAMessageDelete() throws {
    let cap = MessageDeleteBody.maxIds

    #expect(MessageDeleteBody(ids: []) == nil)
    #expect(MessageDeleteBody(ids: (0...cap).map { "id-\($0)" }) == nil)
    let full = try #require(MessageDeleteBody(ids: (1...cap).map { "id-\($0)" }))
    #expect(full.encoded().optJSONArray("ids")?.count == cap)
    #expect(try #require(MessageDeleteBody(ids: ["a"])).encoded().serialized() == #"{"ids":["a"]}"#)

    #expect(MessageDeleteBody.chunks(of: []).isEmpty)
    let ids = (1...250).map { "id-\($0)" }
    let chunks = MessageDeleteBody.chunks(of: ids)
    #expect(chunks.map(\.ids.count) == [100, 100, 50])
    #expect(chunks.flatMap(\.ids) == ids)
  }

  @Test("sends every valid message-delete of the fixture as a frame the receiver reads back")
  func sendsAMessageDelete() throws {
    var sent = 0

    for frame in try ControlFramesFixture.frames()
    where frame.isValid && frame.type == DIDCommType.messageDelete.rawValue {
      let expected = try #require(
        MessageDeleteBody.decode(.object(frame.body)), "\(frame.name)")
      let envelope = try JSONObject(
        parsing: expected.frameOf(from: "did:peer:2.EzFrom", to: "did:peer:2.EzTo", id: "frame-1"))

      #expect(envelope.optString("type", fallback: "") == DIDCommType.messageDelete.rawValue)
      #expect(envelope.optString("id", fallback: "") == "frame-1")
      #expect(envelope.optString("from", fallback: "") == "did:peer:2.EzFrom")
      #expect(envelope.optJSONArray("to")?.count == 1)
      #expect(envelope.optJSONObject("body")?.keys == ["ids"])
      #expect(MessageDeleteBody.decode(envelope.opt("body")) == expected, "\(frame.name)")
      sent += 1
    }

    #expect(sent >= 6)
  }

  @Test("reads a contact-confirm proof only as 32 bytes of canonical unpadded base64url")
  func readsAContactConfirm() throws {
    let verification = try ControlFramesFixture.object("verification")
    let proof = try #require(verification.opt("confirm_proof")?.stringValue)
    let body = JSONValue.object(JSONObject(["proof": .string(proof)]))

    let read = try #require(ContactConfirmBody.decode(body))
    #expect(read.proof.count == ContactFingerprint.proofBytes)
    #expect(read.encoded().serialized() == #"{"proof":"\#(proof)"}"#)
    #expect(read.description == "ContactConfirmBody")
    // the other proofs of the fixture, for another pair and another scan DID, are proofs too
    for name in ["other_pair_confirm_proof", "other_scan_did_confirm_proof"] {
      let other = try #require(verification.opt(name)?.stringValue)
      #expect(other != proof)
      #expect(ContactConfirmBody.decode(.object(JSONObject(["proof": .string(other)]))) != nil)
    }
    #expect(ContactConfirmBody.decode(.object(JSONObject(["proof": .string(proof + "=")]))) == nil)
    #expect(ContactConfirmBody.decode(.object(JSONObject(["proof": .integer(1)]))) == nil)
  }

  @Test("reads the shown flag of an invite handshake as the fixture says")
  func readsTheShownFlag() throws {
    var shown = 0
    for entry in try ControlFramesFixture.entries("shown") {
      let expected: Bool
      if case .bool(let value)? = entry.opt("expect") { expected = value } else { expected = false }
      #expect(
        InviteVerificationBody.parseShown(entry.opt("body")) == expected,
        "\(entry.optString("name"))")
      shown += 1
    }
    #expect(shown == 6)
    #expect(InviteVerificationBody.parseShown(nil) == false)
  }

  private func expectedTimer(_ entry: JSONObject) throws -> ChatTimer? {
    guard let expect = entry.optJSONObject("expect") else { return nil }
    let secs = try #require(expect.opt("secs")?.integerValue)
    let rev = try #require(expect.opt("rev")?.integerValue)
    return ChatTimer(secs: Int(secs), rev: rev)
  }

  private func timerBody(_ secs: Int) -> JSONValue {
    .object(JSONObject(["secs": .integer(Int64(secs)), "rev": .integer(1)]))
  }
}
