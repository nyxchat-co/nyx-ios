import NyxFixtures
import Testing

@testable import NyxProtocol

/// `MentionsCodec` and the body a group message travels in, against `mentions_fixture.json`: the
/// vectors nyx-android's `MentionsFixtureTest` reads byte for byte.
struct MentionsFixtureTests {
  @Test("the fixture is the bytes PROVENANCE.md pins")
  func pinned() throws {
    #expect(try MentionsFixture.sha256() == MentionsFixture.pinnedSha256)
  }

  @Test("an array is kept whole when every rule holds and dropped whole otherwise")
  func arrays() throws {
    let vectors = try MentionsFixture.vectors("arrays")
    #expect(
      vectors.contains { $0.optBoolean("valid") } && vectors.contains { !$0.optBoolean("valid") })
    for vector in vectors {
      let name = vector.optString("name")
      let text = vector.optString("text")
      let decoded = MentionsCodec.decode(vector.opt("mentions"), text: text)
      let expected =
        vector.optBoolean("valid") ? MentionsFixture.mentions(vector.opt("mentions")) : []
      #expect(decoded == expected, "\(name)")
    }
  }

  @Test("a body keeps only the mentions that hold against its text, and a mention prints no DID")
  func bodyChecksItsMentions() {
    let fits = Mention(start: 3, len: 4, did: "did:key:zBob")
    let stale = Mention(start: 5, len: 9, did: "did:key:zBob")

    #expect(ReplyToCodec.bodyOf("hi @Bob", replyTo: nil, mentions: [stale]) == .string("hi @Bob"))
    #expect(
      ReplyToCodec.bodyOf("hi @Bob", replyTo: nil, mentions: [fits, stale]) == .string("hi @Bob"))
    #expect(!"\(fits)".contains("zBob") && !String(reflecting: fits).contains("zBob"))
  }

  @Test("a range at the edge of the integers is refused, not overflowed")
  func hugeNumbers() {
    let wide = #"[{"start":9223372036854775807,"len":9223372036854775807,"did":"did:key:zB"}]"#
    let value = try? JSONValue.parseStrict(wide)

    #expect(MentionsCodec.decode(value, text: "hi @Bob").isEmpty)
  }

  @Test("a body is split into its text and the mentions of a group")
  func bodies() throws {
    for vector in try MentionsFixture.vectors("bodies") {
      let expect = try #require(vector.optJSONObject("expect"))
      let split = ReplyToCodec.splitBody(
        vector.optString("body"), isGroup: vector.optBoolean("group"))
      let name = vector.optString("name")
      #expect(Array(split.text.utf8) == Array(expect.optString("text").utf8), "\(name)")
      #expect(split.mentions == MentionsFixture.mentions(expect.opt("mentions")), "\(name)")
    }
  }

  @Test("a body is written as the fixture has it")
  func encoded() throws {
    for vector in try MentionsFixture.vectors("encode") {
      let reply = vector.optJSONObject("reply_to").map {
        ReplyTo(
          id: $0.optString("id"), senderId: $0.optString("from"), kind: .text,
          text: $0.optNonEmptyString("text"))
      }
      let body = ReplyToCodec.bodyOf(
        vector.optString("text"), replyTo: reply,
        mentions: MentionsFixture.mentions(vector.opt("mentions")))
      let written =
        switch body {
        case .string(let text): text
        default: body.objectValue?.serialized()
        }
      #expect(written == vector.optString("body"), "\(vector.optString("name"))")
    }
  }
}
