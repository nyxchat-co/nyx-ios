import Testing

@testable import NyxProtocol

/// The port of nyx-android's `InboundMessageJsonTest`: how an unpacked DIDComm body reaches the
/// handlers, case for case.
///
/// Since Navia 1.3.3 the FFI hands a String body over as the text itself and an object or array
/// body as its compact JSON text (navia `rust/navia-core/src/ffi/conversions.rs`). These tests pin
/// that object and array text turns back into a `JSONObject` or a `JSONArray`, while every other
/// body stays exactly the text that arrived: plain chat text, numbers, booleans and chat text that
/// happens to look like a JSON string literal, quotes and escapes included. The `build` tests also
/// pin the type gate: a basic chat message body stays the text that arrived whatever it looks
/// like, because org.json would read `[ok]` as `["ok"]` and `{a:1}` as `{"a":1}`, and only the
/// object-bodied types are parsed.
///
/// The sender tests pin that the document carries no sender proof: Navia 2.0.0 unpacks only a
/// frame whose sender it proved, so the handlers read `from` as the proven sender and nothing a
/// peer could claim for itself.
struct InboundMessageJsonTests {
  private static let typeChat = "https://example.org/protocols/basic/1.0/message"
  private static let typeDelivered = "https://didcomm.org/navia/1.0/delivered"
  private static let typeWhistleAccept = "https://didcomm.org/navia-whistle/2.0/accept"
  private static let typeForward = "https://didcomm.org/routing/2.0/forward"
  private static let from = "did:peer:2.EzSenderDid"
  private static let to = "did:peer:2.EzRecipientDid"

  /// `document`'s text, as Android's `toString()`.
  private func text(_ document: JSONObject) throws -> String {
    try #require(document.serialized())
  }

  /// `document` written and read back, as a handler receives it.
  private func onWire(_ document: JSONObject) throws -> JSONObject {
    try JSONObject(parsing: text(document))
  }

  @Test("a body nested thousands of levels deep stays the text that arrived and does not crash")
  func deepBodyStaysText() {
    let deep = String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000)
    let deepObject =
      String(repeating: #"{"a":"#, count: 10_000) + "1" + String(repeating: "}", count: 10_000)

    #expect(InboundMessageJson.bodyValue(deep) == .string(deep))
    #expect(InboundMessageJson.bodyValue(deepObject) == .string(deepObject))
  }

  @Test("a body nested 64 levels deep is read, and one nested 65 levels deep stays the text")
  func theDepthBound() {
    let atBound = String(repeating: "[", count: 64) + String(repeating: "]", count: 64)
    let pastBound = String(repeating: "[", count: 65) + String(repeating: "]", count: 65)

    if case .array = InboundMessageJson.bodyValue(atBound) {} else { Issue.record("not read") }
    #expect(InboundMessageJson.bodyValue(pastBound) == .string(pastBound))
  }

  // MARK: - bodyValue: strings

  @Test("should keep plain text as the same string")
  func keepsPlainText() {
    #expect(
      InboundMessageJson.bodyValue("Hello from Nyx Demo Desk")
        == .string("Hello from Nyx Demo Desk")
    )
  }

  @Test("should keep a body that is a whole JSON string literal as the text that arrived")
  func keepsStringLiteral() {
    // A chat whose real text is "quoted", quotes included, arrives verbatim under 1.3.3
    #expect(InboundMessageJson.bodyValue("\"quoted\"") == .string("\"quoted\""))
  }

  @Test("should keep escapes inside a JSON string literal as typed")
  func keepsEscapesAsTyped() {
    // A typed backslash-n stays two characters, and a typed \" stays backslash plus quote
    let typedBackslashN = #""a\nb""#
    let typedEscapes = #""line one\nsaid \"hi\" šta a\/b""#

    #expect(InboundMessageJson.bodyValue(typedBackslashN) == .string(typedBackslashN))
    #expect(InboundMessageJson.bodyValue(typedEscapes) == .string(typedEscapes))
  }

  @Test("should keep an empty JSON string literal as its two quotes")
  func keepsEmptyStringLiteral() {
    #expect(InboundMessageJson.bodyValue("\"\"") == .string("\"\""))
  }

  @Test("should keep a JSON string literal surrounded by whitespace untouched")
  func keepsSpacedStringLiteral() {
    #expect(InboundMessageJson.bodyValue("  \"hi\"  ") == .string("  \"hi\"  "))
  }

  @Test("should keep a JSON string literal of JSON-looking or number-looking text as a String")
  func keepsJSONLookingStringLiteral() {
    for raw in [#""{\"a\":1}""#, #""[1]""#, #""123""#] {
      #expect(InboundMessageJson.bodyValue(raw) == .string(raw), "expected a String for \(raw)")
    }
  }

  // MARK: - bodyValue: structures

  @Test("should parse an object body into a JSONObject")
  func parsesObjectBody() {
    let value = InboundMessageJson.bodyValue(#"{"ids":["a","b"]}"#)

    guard case .object(let object) = value else {
      Issue.record("expected a JSONObject, got \(value)")
      return
    }
    #expect(object.optJSONArray("ids")?.count == 2)
  }

  @Test("should parse an array body into a JSONArray")
  func parsesArrayBody() {
    let value = InboundMessageJson.bodyValue(#"[1,"x"]"#)

    guard case .array(let array) = value else {
      Issue.record("expected a JSONArray, got \(value)")
      return
    }
    #expect(array.count == 2)
    #expect(array[1] == .string("x"))
  }

  @Test("should parse an object body surrounded by whitespace")
  func parsesSpacedObjectBody() {
    let value = InboundMessageJson.bodyValue("\n  {\"a\":1}  \t")

    guard case .object(let object) = value else {
      Issue.record("expected a JSONObject, got \(value)")
      return
    }
    #expect(object.opt("a") == .integer(1))
  }

  @Test("should parse an array body surrounded by whitespace")
  func parsesSpacedArrayBody() {
    let value = InboundMessageJson.bodyValue("\t[1]\n")

    guard case .array(let array) = value else {
      Issue.record("expected a JSONArray, got \(value)")
      return
    }
    #expect(array[0] == .integer(1))
  }

  // MARK: - bodyValue: text that stays text

  @Test("should keep number and literal looking text as the text typed")
  func keepsNumberAndLiteralText() {
    for raw in ["123", "-1.5e3", "true", "false", "null"] {
      #expect(InboundMessageJson.bodyValue(raw) == .string(raw), "expected a String for \(raw)")
    }
  }

  @Test("should keep empty and whitespace-only bodies unchanged")
  func keepsEmptyAndBlankBodies() {
    #expect(InboundMessageJson.bodyValue("") == .string(""))
    #expect(InboundMessageJson.bodyValue("   ") == .string("   "))
  }

  @Test("should keep text that only starts like a JSON string unchanged")
  func keepsTextStartingLikeString() {
    for raw in ["\"quoted\" and more", "\"unterminated", "\"a\" #\"", "'hi'"] {
      #expect(InboundMessageJson.bodyValue(raw) == .string(raw))
    }
  }

  @Test("should keep text that only starts like a JSON structure unchanged")
  func keepsTextStartingLikeStructure() {
    for raw in [#"{"a":1} tail"#, "{hi}", "hello", "[1, 2] and more"] {
      #expect(InboundMessageJson.bodyValue(raw) == .string(raw), "expected a String for \(raw)")
    }
  }

  /// Android's `JSONTokener.nextClean` returns U+0000 both at the end of the input and for a
  /// literal U+0000, so a check built on it took an object followed by U+0000 for a whole object.
  @Test("should keep an object followed by U+0000 and more text as the text that arrived")
  func keepsObjectFollowedByNulAndText() {
    for raw in ["{\"a\":1}\u{0}rest", "{\"ids\":[\"m-1\"]}\u{0}{}"] {
      #expect(InboundMessageJson.bodyValue(raw) == .string(raw))
    }
  }

  @Test("should keep a structure followed by a lone U+0000 as the text that arrived")
  func keepsStructureFollowedByNul() {
    for raw in ["{\"a\":1}\u{0}", "[1]\u{0}"] {
      #expect(InboundMessageJson.bodyValue(raw) == .string(raw))
    }
  }

  /// `JSONTokener.nextClean` also skips `#`, `//` and block comments after the value.
  @Test("should keep a structure followed by a comment as the text that arrived")
  func keepsStructureFollowedByComment() {
    for raw in [#"{"a":1} // note"#, #"{"a":1} # note"#, #"{"a":1} /* note */"#, "[1]#x"] {
      #expect(InboundMessageJson.bodyValue(raw) == .string(raw), "expected a String for \(raw)")
    }
  }

  // MARK: - Navia body contract

  /// Pins the contract with Navia 1.3.3, which hands a String body over verbatim (navia
  /// `rust/navia-core/src/ffi/conversions.rs`), so the text the sender typed is exactly the text
  /// the FFI delivers and exactly the text the handlers read.
  @Test("chat text round-trips as typed under the AAR 1-3-3 FFI")
  func chatTextRoundTrips() {
    let typedTexts = ["hello", "Hello from Nyx Demo Desk", "123", "true", "\"quoted\"", #""a\nb""#]
    for typed in typedTexts {
      // Given the text the 1.3.3 FFI delivers for a String body is the typed text itself
      let ffiBody = typed

      // When
      let value = InboundMessageJson.bodyValue(ffiBody)

      // Then
      #expect(value == .string(typed), "expected a String for \(typed)")
    }
  }

  // MARK: - build

  @Test("should hand a plain chat body to optString as the text itself")
  func handsPlainChatBodyToOptString() throws {
    let document = InboundMessageJson.build(
      id: "m-1",
      type: Self.typeChat,
      from: Self.from,
      to: [Self.to],
      body: "Hello from Nyx Demo Desk"
    )

    // Exactly how the chat message handler reads it
    #expect(try onWire(document).optString("body") == "Hello from Nyx Demo Desk")
  }

  @Test("should hand a chat body that is a JSON string literal to optString verbatim")
  func handsStringLiteralChatBodyVerbatim() throws {
    for raw in ["\"quoted\"", #""a\nb""#] {
      let document = InboundMessageJson.build(
        id: "m-1",
        type: Self.typeChat,
        from: Self.from,
        to: [Self.to],
        body: raw
      )

      // Exactly how the chat message handler reads it
      #expect(try onWire(document).optString("body") == raw)
    }
  }

  @Test("should hand a chat body that looks like JSON to optString exactly as it arrived")
  func handsJSONLookingChatBodyAsArrived() throws {
    let chatTexts = [
      "[ok]",
      "[edited]",
      "{a:1}",
      #"{"url": "http://x"}"#,
      #"{ "a" : 1.0 }"#,
      "{\n  \"a\": [1, 2]\n}",
    ]
    for raw in chatTexts {
      let document = InboundMessageJson.build(
        id: "m-1",
        type: Self.typeChat,
        from: Self.from,
        to: [Self.to],
        body: raw
      )

      // Exactly how the chat message handler reads it
      #expect(try onWire(document).optString("body") == raw)
    }
  }

  @Test("should keep an object-looking chat body as text when the type is the basic message")
  func keepsObjectLookingChatBodyAsText() {
    let raw = #"{"attachments":[{"id":"att-1"}]}"#

    let document = InboundMessageJson.build(
      id: "m-1",
      type: Self.typeChat,
      from: Self.from,
      to: [Self.to],
      body: raw
    )

    #expect(document.opt("body") == .string(raw))
    #expect(document.optJSONObject("body") == nil)
    #expect(!document.has("attachments"))
  }

  @Test("should keep a delivered receipt body readable as an object")
  func keepsReceiptBodyAsObject() throws {
    let document = InboundMessageJson.build(
      id: "r-1",
      type: Self.typeDelivered,
      from: Self.from,
      to: [Self.to],
      body: #"{"ids":["m-1","m-2"]}"#
    )

    let ids = try onWire(document).optJSONObject("body")?.optJSONArray("ids")
    #expect(ids?.count == 2)
    #expect(ids?.optString(0) == "m-1")
  }

  @Test("should hand an object body followed by U+0000 to handlers as text")
  func handsObjectFollowedByNulAsText() throws {
    let raw = "{\"ids\":[\"m-1\"]}\u{0}{}"
    let document = InboundMessageJson.build(
      id: "r-1",
      type: Self.typeDelivered,
      from: Self.from,
      to: [Self.to],
      body: raw
    )

    // Exactly how the delivered receipt and chat message handlers read it
    let parsed = try onWire(document)
    #expect(parsed.optJSONObject("body") == nil)
    #expect(parsed.optString("body") == raw)
  }

  @Test("should keep a whistle accept body readable as an object")
  func keepsWhistleAcceptBodyAsObject() throws {
    let document = InboundMessageJson.build(
      id: "a-1",
      type: Self.typeWhistleAccept,
      from: Self.from,
      to: [Self.to],
      body: #"{"org_id":"org_demo","nonce":"n-123"}"#
    )

    #expect(try onWire(document).optJSONObject("body")?.optString("nonce") == "n-123")
  }

  @Test("should leave the attachments of a forward message inside its body")
  func leavesForwardAttachmentsInBody() {
    let document = InboundMessageJson.build(
      id: "f-1",
      type: Self.typeForward,
      from: Self.from,
      to: [Self.to],
      body: #"{"next":"did:peer:2.Next","attachments":[{"id":"att-1"}]}"#
    )

    // No handler reads a forward's attachments, so the document carries its body as it arrived
    #expect(!document.has("attachments"))
    let attachments = document.optJSONObject("body")?.optJSONArray("attachments")
    #expect(attachments?.count == 1)
    #expect(attachments?.optJSONObject(0)?.optString("id") == "att-1")
  }

  @Test("should carry id, type and every recipient")
  func carriesIDTypeAndRecipients() {
    let document = InboundMessageJson.build(
      id: "m-1",
      type: Self.typeChat,
      from: Self.from,
      to: [Self.to, "did:peer:2.EzSecondRecipient"],
      body: "hi"
    )

    #expect(document.opt("id") == .string("m-1"))
    #expect(document.opt("type") == .string(Self.typeChat))
    #expect(document.opt("from") == .string(Self.from))
    let to = document.optJSONArray("to")
    #expect(to?.count == 2)
    #expect(to?.optString(0) == Self.to)
    #expect(to?.optString(1) == "did:peer:2.EzSecondRecipient")
  }

  @Test("should omit from when the message has no sender")
  func omitsFromWithoutSender() {
    let document = InboundMessageJson.build(
      id: "m-1",
      type: Self.typeChat,
      from: nil,
      to: [Self.to],
      body: "hi"
    )

    #expect(!document.has("from"))
  }

  // MARK: - build: no sender proof

  @Test("should carry no sender proof field, because unpack returns only a proven sender")
  func carriesNoSenderProof() throws {
    let document = try onWire(
      InboundMessageJson.build(
        id: "r-1",
        type: Self.typeDelivered,
        from: Self.from,
        to: [Self.to],
        body: #"{"ids":["m-1"]}"#
      )
    )

    // Nothing a peer could claim for itself, and nothing a handler would have to check again
    #expect(!document.has("authenticated"))
    #expect(!document.has("anonymous_sender"))
    #expect(!document.has("encrypted_from_kid"))
    #expect(!document.has("sign_from"))
    #expect(document.opt("from") == .string(Self.from))
  }

  @Test("should keep the chat body gate and the object body of a receipt")
  func keepsChatBodyGate() {
    let chat = InboundMessageJson.build(
      id: "m-1", type: Self.typeChat, from: Self.from, to: [Self.to], body: "[ok]")
    let receipt = InboundMessageJson.build(
      id: "r-1", type: Self.typeDelivered, from: Self.from, to: [Self.to],
      body: #"{"ids":["m-1"]}"#)

    // The chat body stays the text that arrived, and the receipt body is still an object
    #expect(chat.opt("body") == .string("[ok]"))
    #expect(receipt.optJSONObject("body")?.optJSONArray("ids")?.optString(0) == "m-1")
  }

  @Test(
    "should write the mediator's received time into the handler document, and nothing without one")
  func writesReceivedTime() {
    let with = InboundMessageJson.build(
      id: "m-1", type: Self.typeChat, from: "did:peer:2.A", to: ["did:peer:2.B"], body: "hi",
      receivedAt: 1_700_000_000_000)
    let without = InboundMessageJson.build(
      id: "m-1", type: Self.typeChat, from: "did:peer:2.A", to: ["did:peer:2.B"], body: "hi")

    #expect(with.optLong("received_at") == 1_700_000_000_000)
    #expect(!without.has("received_at"))
  }

  @Test(
    "should write the time a resend was written into the handler document, and nothing without one")
  func writesSentTime() {
    let with = InboundMessageJson.build(
      id: "m-1", type: Self.typeChat, from: "did:peer:2.A", to: ["did:peer:2.B"], body: "hi",
      receivedAt: 1_700_000_000_000, channel: InboundChannel.ratchet, sentAt: 1_699_999_000_000)
    let without = InboundMessageJson.build(
      id: "m-1", type: Self.typeChat, from: "did:peer:2.A", to: ["did:peer:2.B"], body: "hi",
      receivedAt: 1_700_000_000_000, channel: InboundChannel.ratchet)

    #expect(with.optLong("sent_at") == 1_699_999_000_000)
    #expect(!without.has("sent_at"))
  }

  // MARK: - render

  @Test("should render an empty document that names no type when a body cannot be written back")
  func rendersEmptyDocumentForUnwritableBody() throws {
    let document = InboundMessageJson.build(
      id: "m-1",
      type: "https://didcomm.org/navia/1.0/delivered",
      from: "did:peer:2.EzPeer",
      to: ["did:peer:2.EzOwn"],
      body: #"{"ids":["a",1e999]}"#
    )

    let text = InboundMessageJson.render(document)

    #expect(text == InboundMessageJson.emptyDocument)
    #expect(try !JSONObject(parsing: text).has("type"))
  }

  // MARK: - The body's size on the wire

  @Test("should carry the UTF-8 length of the body text for an object body")
  func carriesBodyTextLengthForObjectBody() throws {
    // Given a number org.json cannot keep: its 60 digits come back as 1.0E-60
    let body =
      #"{"features":["attachments/1"],"x":0.000000000000000000000000000000000000000000000000000000000001}"#

    let document = InboundMessageJson.build(
      id: "m-1",
      type: "https://didcomm.org/navia/1.0/features",
      from: Self.from,
      to: [Self.to],
      body: body
    )

    // Then the size is the text's, not the parsed body's
    let rendered = try JSONObject(parsing: InboundMessageJson.render(document))
    #expect(InboundBodySize.of(rendered) == body.utf8.count)
    let parsedBody = try #require(document.optJSONObject("body")?.serialized())
    #expect(parsedBody.utf16.count < body.utf16.count)
  }

  @Test("should carry the UTF-8 length of a basic body with characters of several bytes")
  func carriesBodyTextLengthForMultibyteText() {
    let text = "Zdravo šefe 😀 €"

    let document = InboundMessageJson.build(
      id: "m-2",
      type: Self.typeChat,
      from: Self.from,
      to: [Self.to],
      body: text
    )

    #expect(InboundBodySize.of(document) == text.utf8.count)
    #expect(document.opt("body") == .string(text))
  }

  @Test("should read a body size only when it is a JSON integer of at least zero")
  func readsBodySizeOnlyAsNonNegativeInteger() throws {
    func document(_ value: JSONValue) throws -> JSONObject {
      var document = JSONObject()
      try document.put(InboundBodySize.fieldBodyBytes, value)
      return document
    }

    #expect(InboundBodySize.of(try document(.integer(12))) == 12)
    #expect(InboundBodySize.of(try document(.string("12"))) == nil)
    #expect(InboundBodySize.of(try document(.double(12.0))) == nil)
    #expect(InboundBodySize.of(try document(.integer(-1))) == nil)
    #expect(InboundBodySize.of(JSONObject()) == nil)
  }
}
