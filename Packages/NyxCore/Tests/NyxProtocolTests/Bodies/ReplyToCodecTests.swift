import Testing

@testable import NyxProtocol

/// The port of nyx-android's `ReplyToCodecTest`: the `reply_to` object and the body it travels in
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"), under its test names. Its
/// `isOverBudget` case needs the chat byte budget of the domain's `MessageText`, so it is
/// `ReplyToBudgetTests` in NyxDomainTests. `ReplyToFixtureTests` and `LinkPreviewFixtureTests` hold
/// the same codec to what Android's own code wrote for a wider set of inputs.
struct ReplyToCodecTests {
  private let reply = ReplyTo(id: "orig-1", senderId: "did:key:zBob", kind: .text, text: "lunch?")
  private let preview = LinkPreview(
    url: "https://example.org/a", title: "Example", pageDescription: "A page",
    thumb: [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
  private let textWithLink = "see https://example.org/a now"

  /// `reply` encoded, as a test needs its text.
  private func encoded(_ reply: ReplyTo) throws -> String {
    try #require(ReplyToCodec.encode(reply))
  }

  @Test("a reply survives encode and decode")
  func survivesEncodeAndDecode() throws {
    #expect(ReplyToCodec.decode(try encoded(reply)) == reply)
  }

  @Test("media without a caption leaves the text out of the object")
  func mediaWithoutACaption() throws {
    let json = try JSONObject(
      parsing: try encoded(ReplyTo(id: "orig-2", senderId: "did:key:zBob", kind: .voice)))

    #expect(!json.has("text"))
    #expect(try json.getString("kind") == "voice")
  }

  @Test("a missing or invalid id decodes to nothing")
  func aMissingOrInvalidId() {
    #expect(ReplyToCodec.decode(#"{"from":"did:key:zBob","kind":"text"}"#) == nil)
    #expect(ReplyToCodec.decode(#"{"id":"","kind":"text"}"#) == nil)
    #expect(ReplyToCodec.decode(#"{"id":"has space é","kind":"text"}"#) == nil)
    #expect(ReplyToCodec.decode(#"{"id":7}"#) == nil)
    #expect(ReplyToCodec.decode("not json") == nil)
    #expect(ReplyToCodec.decode(nil) == nil)
  }

  @Test("an unknown kind reads as text")
  func anUnknownKind() {
    #expect(ReplyToCodec.decode(#"{"id":"a","kind":"hologram"}"#)?.kind == .text)
    #expect(ReplyToCodec.decode(#"{"id":"a"}"#)?.kind == .text)
  }

  @Test("a long snippet is cut to 160 code points without splitting a surrogate pair")
  func aLongSnippetIsCut() throws {
    let emoji = "😀"
    let long = String(repeating: emoji, count: 200)

    var longReply = reply
    longReply.text = long
    let cut = ReplyToCodec.decode(try encoded(longReply))?.text ?? ""

    #expect(cut.unicodeScalars.count == 160)
    #expect(cut.utf8.elementsEqual(String(repeating: emoji, count: 160).utf8))
    // And a peer's over-long snippet is cut on the way in too
    var peer = JSONObject()
    peer.put("id", "a")
    peer.put("text", long)
    let incoming = ReplyToCodec.decode(try #require(peer.serialized()))?.text ?? ""
    #expect(incoming.unicodeScalars.count == 160)
  }

  @Test("a plain message keeps its string body")
  func aPlainMessageKeepsItsStringBody() {
    #expect(ReplyToCodec.bodyOf("hello", replyTo: nil) == .string("hello"))
  }

  @Test("a reply body is an object holding the text and the quote, with U+0000 removed from both")
  func aReplyBodyIsAnObject() throws {
    var quoted = reply
    quoted.text = "lun\u{0}ch?"
    let body = try #require(ReplyToCodec.bodyOf("yes\u{0}", replyTo: quoted).objectValue)

    #expect(try body.getString("text") == "yes")
    let quote = try #require(body.optJSONObject("reply_to"))
    #expect(try quote.getString("id") == "orig-1")
    #expect(try quote.getString("from") == "did:key:zBob")
    #expect(try quote.getString("kind") == "text")
    #expect(try quote.getString("text") == "lunch?")
  }

  @Test("splitBody reads back what bodyOf wrote")
  func splitBodyReadsBackBodyOf() throws {
    let body = try #require(ReplyToCodec.bodyOf("yes", replyTo: reply).objectValue?.serialized())

    let split = ReplyToCodec.splitBody(body)

    #expect(split.text == "yes")
    #expect(split.replyTo == reply)
  }

  @Test("splitBody returns anything that is not a whole reply object verbatim")
  func splitBodyReturnsAnythingElseVerbatim() {
    let bodies = [
      "hello",
      "",
      #"{"text":"no quote"}"#,
      #"{"reply_to":{"id":"a"}}"#,
      #"{"text":5,"reply_to":{"id":"a"}}"#,
      #"{"text":"x","reply_to":"a"}"#,
      #"{"text":"x","reply_to":{"id":"a"}} trailing"#,
      #"{"text":"x","reply_to":{"id":"a"}} // comment"#,
      #"[{"text":"x"}]"#,
      "{'text':'x','reply_to':{'id':'a'}} #",
    ]
    for body in bodies {
      let split = ReplyToCodec.splitBody(body)
      #expect(split.text.utf8.elementsEqual(body.utf8), "text of: \(body)")
      #expect(split.replyTo == nil, "no quote for: \(body)")
    }
  }

  @Test("a reply to an unusable id keeps the text and drops only the quote")
  func aReplyToAnUnusableId() {
    let split = ReplyToCodec.splitBody(#"{"text":"yes","reply_to":{"id":""}}"#)

    #expect(split.text == "yes")
    #expect(split.replyTo == nil)
  }

  @Test("a body nested thousands of levels deep stays plain text and does not crash")
  func aBodyNestedThousandsOfLevelsDeep() {
    let deep = String(repeating: "[", count: 10_000)
    let deepObject =
      #"{"text":"x","reply_to":"# + String(repeating: #"{"a":"#, count: 10_000)

    #expect(ReplyToCodec.splitBody(deep) == .init(text: deep, replyTo: nil))
    #expect(ReplyToCodec.splitBody(deepObject) == .init(text: deepObject, replyTo: nil))
    #expect(
      ReplyToCodec.decode(#"{"id":"a","x":"# + String(repeating: "[", count: 10_000)) == nil)
  }

  @Test("the lenient forms org json reads are not a reply")
  func theLenientFormsAreNotAReply() {
    let bodies = [
      "{text:hi,reply_to:{id:abc}}",
      "{'text':'hi','reply_to':{'id':'abc'}}",
      #"{"text":"hi";"reply_to":{"id":"abc"}}"#,
      #"{"text":"hi","reply_to"={"id":"abc"}}"#,
      #"{"text":"hi","reply_to":{"id":abc}}"#,
    ]
    for body in bodies {
      let split = ReplyToCodec.splitBody(body)
      #expect(split.text.utf8.elementsEqual(body.utf8), "text of: \(body)")
      #expect(split.replyTo == nil, "no quote for: \(body)")
    }
    // Strict JSON with numbers, booleans and nulls elsewhere in the object is still a reply
    let strict = #"{"text":"hi","n":-1.5e3,"b":true,"z":null,"reply_to":{"id":"abc"}}"#
    #expect(ReplyToCodec.splitBody(strict).replyTo?.id == "abc")
  }

  @Test("a sender longer than the gateway's DID limit is not a quote")
  func aSenderLongerThanTheGatewaysDidLimit() throws {
    let tooLong = "did:key:" + String(repeating: "z", count: ReplyToCodec.maxDIDBytes)
    let atLimit = String(repeating: "z", count: ReplyToCodec.maxDIDBytes)

    func quote(from: String) throws -> String {
      var json = JSONObject()
      json.put("id", "a")
      json.put("from", from)
      return try #require(json.serialized())
    }

    #expect(ReplyToCodec.decode(try quote(from: tooLong)) == nil)
    #expect(ReplyToCodec.decode(try quote(from: atLimit))?.senderId == atLimit)
  }

  @Test("a link_preview that is not an object is no preview and no reply either")
  func aLinkPreviewThatIsNotAnObject() {
    let body = #"{"text":"hi","link_preview":"x"}"#

    #expect(ReplyToCodec.splitBody(body) == .init(text: body, replyTo: nil))
  }

  @Test("a body that holds only a link preview without a title is its text, with no reply")
  func aBodyWithOnlyALinkPreviewWithoutATitle() {
    let body =
      #"{"text":"see https://example.org/a","link_preview":{"url":"https://example.org/a"}}"#

    let split = ReplyToCodec.splitBody(body)

    #expect(split.text == "see https://example.org/a")
    #expect(split.replyTo == nil)
    #expect(split.linkPreview == nil)
  }

  // MARK: A link preview in the body

  @Test("a preview and a reply travel in one body and read back together")
  func aPreviewAndAReplyTravelInOneBody() throws {
    let body = try #require(
      ReplyToCodec.bodyOf(textWithLink, replyTo: reply, linkPreview: preview).objectValue)

    #expect(Set(body.keys) == ["text", "reply_to", "link_preview"])
    let split = ReplyToCodec.splitBody(try #require(body.serialized()))

    #expect(split.text == textWithLink)
    #expect(split.replyTo == reply)
    #expect(split.linkPreview == preview)
  }

  @Test("a preview alone is an object body with no reply_to")
  func aPreviewAloneIsAnObjectBody() throws {
    let body = try #require(
      ReplyToCodec.bodyOf(textWithLink, replyTo: nil, linkPreview: preview).objectValue)

    #expect(Set(body.keys) == ["text", "link_preview"])
    let split = ReplyToCodec.splitBody(try #require(body.serialized()))
    #expect(split.text == textWithLink)
    #expect(split.replyTo == nil)
    #expect(split.linkPreview == preview)
  }

  @Test("a whistle thread drops the preview and keeps the text and the quote")
  func aWhistleThreadDropsThePreview() throws {
    let body = try #require(
      ReplyToCodec.bodyOf(textWithLink, replyTo: reply, linkPreview: preview).objectValue?
        .serialized())

    let split = ReplyToCodec.splitBody(body, isWhistle: true)

    #expect(split.text == textWithLink)
    #expect(split.replyTo == reply)
    #expect(split.linkPreview == nil)
  }

  @Test("a url that is not in the text drops the preview and keeps the text")
  func aUrlThatIsNotInTheTextDropsThePreview() throws {
    let body = try #require(
      ReplyToCodec.bodyOf("no link here", replyTo: nil, linkPreview: preview).objectValue?
        .serialized())

    let split = ReplyToCodec.splitBody(body)

    #expect(split.text == "no link here")
    #expect(split.linkPreview == nil)
  }

  // MARK: A timer in the body

  @Test("a timer alone is an object body, and its text is not shown as JSON")
  func aTimerAloneIsAnObjectBody() throws {
    let timer = ChatTimer(secs: 86_400, rev: 3)
    let body = try #require(ReplyToCodec.bodyOf("hi", replyTo: nil, timer: timer).objectValue)

    #expect(Set(body.keys) == ["text", "timer"])
    #expect(body.serialized() == #"{"text":"hi","timer":{"secs":86400,"rev":3}}"#)
    let split = ReplyToCodec.splitBody(try #require(body.serialized()))
    #expect(split.text == "hi")
    #expect(split.replyTo == nil)
    #expect(split.linkPreview == nil)
    #expect(split.timer == timer)
  }

  @Test("the body Android writes for a chat with a timer reads as its text and its timer")
  func androidsBodyWithATimer() {
    let split = ReplyToCodec.splitBody(#"{"text":"hi","timer":{"secs":86400,"rev":3}}"#)

    #expect(split == .init(text: "hi", replyTo: nil, timer: ChatTimer(secs: 86_400, rev: 3)))
  }

  @Test("a timer that is switched off still makes the body an object, and reads as off")
  func aTimerSwitchedOff() {
    let split = ReplyToCodec.splitBody(#"{"text":"hi","timer":{"secs":0,"rev":4}}"#)

    #expect(split.text == "hi")
    #expect(split.timer == ChatTimer(secs: 0, rev: 4))
  }

  @Test("a reply, a preview and a timer travel in one body and read back together")
  func aReplyAPreviewAndATimer() throws {
    let timer = ChatTimer(secs: 300, rev: 1)
    let body = try #require(
      ReplyToCodec.bodyOf(textWithLink, replyTo: reply, linkPreview: preview, timer: timer)
        .objectValue)

    #expect(Set(body.keys) == ["text", "reply_to", "link_preview", "timer"])
    let split = ReplyToCodec.splitBody(try #require(body.serialized()))

    #expect(split.text == textWithLink)
    #expect(split.replyTo == reply)
    #expect(split.linkPreview == preview)
    #expect(split.timer == timer)
  }

  @Test("a timer that cannot be read is absent and the text still shows as text")
  func anUnreadableTimer() {
    let bodies = [
      #"{"text":"hi","timer":{"secs":"60","rev":1}}"#,
      #"{"text":"hi","timer":{"secs":60,"rev":0}}"#,
      #"{"text":"hi","timer":{"secs":60}}"#,
      #"{"text":"hi","timer":{}}"#,
    ]
    for body in bodies {
      let split = ReplyToCodec.splitBody(body)
      #expect(split.text == "hi", "text of: \(body)")
      #expect(split.timer == nil, "timer of: \(body)")
    }
  }

  @Test("a timer that is not an object leaves the body verbatim")
  func aTimerThatIsNotAnObject() {
    let body = #"{"text":"hi","timer":86400}"#

    #expect(ReplyToCodec.splitBody(body) == .init(text: body, replyTo: nil))
  }

  @Test("a whistle thread ignores the timer and keeps the text")
  func aWhistleIgnoresTheTimer() {
    let split = ReplyToCodec.splitBody(
      #"{"text":"hi","timer":{"secs":86400,"rev":3}}"#, isWhistle: true)

    #expect(split == .init(text: "hi", replyTo: nil))
  }

  @Test("a secs outside the range is clamped as a content message's is")
  func aTimerIsClamped() {
    let split = ReplyToCodec.splitBody(#"{"text":"hi","timer":{"secs":5,"rev":2}}"#)

    #expect(split.timer == ChatTimer(secs: ChatTimerCodec.minSecs, rev: 2))
  }

  @Test("the limits are Android's: 160 code points of snippet and 2048 bytes of sender")
  func theLimits() {
    #expect(ReplyToCodec.maxSnippetCodePoints == 160)
    #expect(ReplyToCodec.maxDIDBytes == 2048)
  }
}
