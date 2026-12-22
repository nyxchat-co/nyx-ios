import NyxFixtures
import NyxProtocol
import Testing

@testable import NyxDomain

/// `MessageEditBody` against `control_frames_fixture.json` and nyx-android's `MessageEditCodec`:
/// the edit frames the fixture holds, and the limits of the text that the domain's `MessageText`
/// gives. With `ControlFramesFixtureTests` for the reactions, the port of nyx-android's
/// `ReactionEditFramesSendTest`.
@Suite
struct MessageEditBodyTests {
  private static let url = "https://example.org/a"

  @Test("reads each message-edit frame of the fixture as it says a receiver reads it")
  func readsTheFixtureFrames() throws {
    var read = 0

    for frame in try ControlFramesFixture.frames()
    where frame.type == DIDCommType.messageEdit.rawValue {
      let edit = MessageEditBody.decode(.object(frame.body))
      if frame.isValid {
        let expect = try #require(frame.expect, "\(frame.name)")
        #expect(edit?.encoded() == ControlFramesFixture.withoutNulls(expect), "\(frame.name)")
        // and written back it is the body that came in, byte for byte
        #expect(edit?.encoded().serialized() == frame.body.serialized(), "\(frame.name)")
        // a member it does not know changes nothing
        var extended = frame.body
        extended["x_unknown"] = .integer(7)
        #expect(MessageEditBody.decode(.object(extended)) == edit, "\(frame.name)")
      } else {
        #expect(edit == nil, "\(frame.name)")
      }
      read += 1
    }

    #expect(read == 6)
  }

  @Test(
    "reads the mentions of an edit as nyx-android does: all of them against the new text, or none")
  func readsMentions() throws {
    let vectors = try MentionsFixture.vectors("edits")
    #expect(vectors.count > 3)
    for vector in vectors {
      let body = try #require(vector.optJSONObject("body"))
      let edit = try #require(MessageEditBody.decode(.object(body)), "\(vector.optString("name"))")
      #expect(
        edit.mentions == MentionsFixture.mentions(vector.opt("expect_mentions")),
        "\(vector.optString("name"))")
    }
  }

  @Test("writes the mentions after the link preview, and keeps them when the preview is dropped")
  func writesMentions() throws {
    let mentions = [Mention(start: 3, len: 4, did: "did:key:zB")]
    let edit = MessageEditBody(id: "m1", at: 3, text: "hi @Bob", mentions: mentions)
    #expect(
      edit.encoded().serialized()
        == #"{"id":"m1","at":3,"text":"hi @Bob","mentions":[{"start":3,"len":4,"did":"did:key:zB"}]}"#
    )

    let url = Self.url
    let preview = LinkPreview(
      url: url, title: "T",
      thumb: [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: LinkPreviewCodec.maxThumbBytes - 3))
    let nearly =
      "@Bob \(url) " + String(repeating: "x", count: MessageText.maxChatTextBytes - 27 - 100)
    let long = MessageEditBody(
      id: "m1", at: 2, text: nearly, linkPreview: preview,
      mentions: [Mention(start: 0, len: 4, did: "did:key:zB")])

    let fitted = long.encoded()
    #expect(fitted.opt("link_preview") == nil)
    #expect(Set(fitted.keys) == ["id", "at", "text", "mentions"])
    #expect(MessageEditBody.decode(.object(fitted))?.mentions == long.mentions)
  }

  @Test("reads an at past the 32-bit range, which a counter in milliseconds is")
  func readsAt64Bit() throws {
    let body = try JSONObject(parsing: #"{"id":"m1","at":1764000000000,"text":"hi"}"#)

    #expect(MessageEditBody.decode(.object(body))?.at == 1_764_000_000_000)
    #expect(
      MessageEditBody.decode(
        .object(try JSONObject(parsing: #"{"id":"m1","at":9223372036854775807,"text":"hi"}"#)))?.at
        == .max)
    #expect(
      MessageEditBody.decode(
        .object(try JSONObject(parsing: #"{"id":"m1","at":9223372036854775808,"text":"hi"}"#)))
        == nil)
  }

  @Test(
    "leaves as a message of its own: its type, its parties, a fresh id and the body it reads back")
  func leavesAsAFrame() throws {
    let edit = MessageEditBody(id: "m1", at: 7, text: "a\u{0}b")

    let frames = [
      edit.frame(from: "did:a", to: "did:b"), edit.frame(from: "did:a", to: "did:b"),
    ].map { try? JSONObject(parsing: $0) }

    let first = try #require(frames[0])
    #expect(first.optString("type", fallback: "") == DIDCommType.messageEdit.rawValue)
    #expect(first.optString("from", fallback: "") == "did:a")
    #expect(first.optJSONArray("to")?.count == 1)
    #expect(
      MessageEditBody.decode(first.opt("body")) == MessageEditBody(id: "m1", at: 7, text: "ab"))
    // never the id of the message it edits, or the journal would take it for that message
    #expect(first.optString("id", fallback: "") != "m1")
    #expect(first.optString("id", fallback: "") != frames[1]?.optString("id", fallback: ""))
  }

  @Test("refuses a text that is only whitespace, and one over the chat budget")
  func holdsTheTextToTheChatLimits() {
    func body(_ text: String) -> JSONValue {
      .object(JSONObject(["id": "m1", "at": 1, "text": .string(text)]))
    }

    #expect(MessageEditBody.decode(body("  \u{3000}\n")) == nil)
    #expect(MessageEditBody.decode(body("x")) != nil)
    let fitting = String(repeating: "x", count: MessageText.maxChatTextBytes)
    #expect(MessageEditBody.decode(body(fitting)) != nil)
    #expect(MessageEditBody.decode(body(fitting + "x")) == nil)
    #expect(MessageEditBody.decode(body("a\u{0}b")) == nil)
  }

  @Test("keeps a link preview that obeys a chat message's rules and drops one that does not")
  func readsTheLinkPreview() throws {
    let preview = LinkPreview(url: Self.url, title: "Title")
    let withPreview = MessageEditBody(
      id: "m1", at: 2, text: "see \(Self.url)", linkPreview: preview)

    let kept = MessageEditBody.decode(.object(withPreview.encoded()))
    #expect(kept == withPreview)
    #expect(kept?.description == "MessageEditBody(hasPreview=true)")

    // a url the text does not hold, byte for byte, is no preview; the edit itself stands
    var wrong = withPreview.encoded()
    wrong["text"] = "no link here"
    let dropped = MessageEditBody.decode(.object(wrong))
    #expect(dropped?.text == "no link here")
    #expect(dropped?.linkPreview == nil)
    #expect(dropped?.description == "MessageEditBody(hasPreview=false)")
  }

  @Test("writes U+0000 out of the text, and the members in order")
  func writesTheMembersInOrder() {
    let edit = MessageEditBody(id: "m1", at: 3, text: "a\u{0}b")

    #expect(edit.encoded().serialized() == #"{"id":"m1","at":3,"text":"ab"}"#)
  }

  @Test("writes the link preview unless the body would be over the chat text budget")
  func fitsThePreviewToTheBudget() throws {
    let url = "https://example.org/a"
    let preview = LinkPreview(
      url: url, title: "T",
      thumb: [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: LinkPreviewCodec.maxThumbBytes - 3))
    let short = MessageEditBody(id: "m1", at: 2, text: "see \(url)", linkPreview: preview)
    let nearly = "\(url) " + String(repeating: "x", count: MessageText.maxChatTextBytes - 22 - 100)
    let long = MessageEditBody(id: "m1", at: 2, text: nearly, linkPreview: preview)

    #expect(short.encoded().opt("link_preview") != nil)
    #expect(MessageText.isOverChatBudget(nearly) == false)
    // the text still goes, without the preview
    let fitted = long.encoded()
    #expect(fitted.opt("link_preview") == nil)
    #expect(try fitted.getString("text") == nearly)
    #expect(Set(fitted.keys) == ["id", "at", "text"])
    #expect(MessageEditBody.decode(.object(fitted))?.linkPreview == nil)
  }
}
