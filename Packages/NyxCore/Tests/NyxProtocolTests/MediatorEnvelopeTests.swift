import Testing

@testable import NyxProtocol

/// The port of nyx-android's `MediatorEnvelopeTest`: `MediatorEnvelope`, the wire contract between
/// the client and navia-server, case for case.
///
/// The load-bearing decision here is which id goes into our ACK's `body.ids`. The mediator keys
/// its delivery window on the `delivery_id` it issues; ACKing the inner DIDComm message id instead
/// matches nothing server-side, and the window stalls once ten deliveries go unacknowledged.
struct MediatorEnvelopeTests {
  private static let jweObject: JSONObject = {
    var jwe = JSONObject()
    jwe.put("protected", "eyJ0eXAiOiJhcHBsaWNhdGlvbi9kaWRjb21tLWVuY3J5cHRlZCtqc29uIn0")
    jwe.put("iv", "iv-value")
    jwe.put("ciphertext", "ciphertext-value")
    jwe.put("tag", "tag-value")
    return jwe
  }()

  /// The JWE's text, as Android's `jwe.toString()`.
  private let jwe = Self.jweObject.serialized() ?? ""

  private func ciphertext(of payload: String) throws -> String {
    try JSONObject(parsing: payload).optString("ciphertext")
  }

  // MARK: - received_at

  @Test(
    "a call-lane frame reads its integer age_ms, and takes the missing age without one",
    arguments: [
      (#"{"delivery_id":"d","lane":"call","age_ms":1840,"json":{}}"#, Int64?.some(1_840)),
      (#"{"delivery_id":"d","lane":"call","age_ms":-5,"json":{}}"#, 0),
      (#"{"delivery_id":"d","lane":"call","json":{}}"#, 50_000),
      (#"{"delivery_id":"d","lane":"call","age_ms":"7","json":{}}"#, 50_000),
      (#"{"delivery_id":"d","lane":"call","age_ms":1.5,"json":{}}"#, 50_000),
      (#"{"delivery_id":"d","json":{}}"#, nil),
    ])
  func callLaneAge(_ frame: String, _ age: Int64?) {
    #expect(MediatorEnvelope.callLane(frame, missingAgeMs: 50_000)?.ageMs == age)
  }

  @Test(
    "a call-lane frame's ring_id is 16 lowercase hex digits, not all zero, and else absent",
    arguments: [
      (#""a0a1a2a3a4a5a6a7""#, String?.some("a0a1a2a3a4a5a6a7")),
      (#""0000000000000000""#, nil),
      (#""A0A1A2A3A4A5A6A7""#, nil),
      (#""a0a1a2a3a4a5a6a""#, nil),
      (#""a0a1a2a3a4a5a6a7a""#, nil),
      (#""a0a1a2a3a4a5a6g7""#, nil),
      ("1234567812345678", nil),
      ("null", nil),
    ])
  func callLaneRingID(_ member: String, _ ringID: String?) {
    let frame = #"{"delivery_id":"d","lane":"call","ring_id":\#(member),"json":{}}"#

    let lane = MediatorEnvelope.callLane(frame, missingAgeMs: 50_000)

    #expect(lane != nil)
    #expect(lane?.ringID == ringID)
  }

  @Test("should read received_at from a delivery frame")
  func readsReceivedAt() {
    let frame = #"{"delivery_id":"delivery-1","received_at":1700000000000,"json":\#(jwe)}"#

    #expect(MediatorEnvelope.parse(frame).receivedAt == 1_700_000_000_000)
  }

  @Test("should have no received_at on an older mediator's frame")
  func noReceivedAtOnOlderMediator() {
    let frame = #"{"delivery_id":"delivery-1","json":\#(jwe)}"#

    #expect(MediatorEnvelope.parse(frame).receivedAt == nil)
  }

  @Test(
    "should read a garbage received_at as none",
    arguments: [
      "\"yesterday\"", "1700000000000.5", "1.7e12", "-5", "0", "true", "null",
      "9999999999999999", "{}", "[1]",
    ])
  func garbageReceivedAt(value: String) {
    let frame =
      #"{"delivery_id":"delivery-1","received_at":"# + value
      + #","json":"eyJhbGciOiJkaXIifQ"}"#

    #expect(MediatorEnvelope.parse(frame).receivedAt == nil)
  }

  @Test("should take no received_at from a frame that has no json member")
  func noReceivedAtWithoutJSONMember() {
    // Without a `json` member the frame is itself the payload, which the sender wrote: only the
    // wrapper the mediator builds (`build_delivery_frame`) carries the mediator's own time
    let bareWithID = #"{"delivery_id":"d-1","received_at":1700000000000,"protected":"p"}"#
    let bare = #"{"received_at":1700000000000,"protected":"p","ciphertext":"c"}"#

    #expect(MediatorEnvelope.parse(bareWithID).receivedAt == nil)
    #expect(MediatorEnvelope.parse(bare).receivedAt == nil)
  }

  @Test("should read received_at from the wrapper and not from the json member's own")
  func receivedAtOfTheWrapperOnly() {
    let inner = #"{"received_at":1700000000111,"ciphertext":"c"}"#
    let frame = #"{"delivery_id":"d-1","received_at":1700000000000,"json":\#(inner)}"#
    let noTime = #"{"delivery_id":"d-1","json":\#(inner)}"#

    #expect(MediatorEnvelope.parse(frame).receivedAt == 1_700_000_000_000)
    #expect(MediatorEnvelope.parse(noTime).receivedAt == nil)
  }

  @Test("should have no received_at on a frame org.json cannot read")
  func noReceivedAtOnUnreadableFrame() {
    let frame = #"{"delivery_id":"d-1","received_at":1700000000000,"x":1e999}"#

    #expect(MediatorEnvelope.parse(frame).receivedAt == nil)
  }

  @Test("should keep the redelivery key of a delivery whatever received_at says")
  func redeliveryKeyIgnoresReceivedAt() {
    let first =
      #"{"delivery_id":"delivery-1","received_at":1700000000000,"json":"eyJhbGciOiJkaXIifQ"}"#
    let second =
      #"{"delivery_id":"delivery-2","received_at":1700000999000,"json":"eyJhbGciOiJkaXIifQ"}"#
    let bare1 = #"{"delivery_id":"delivery-1","received_at":1700000000000,"protected":"p"}"#
    let bare2 = #"{"delivery_id":"delivery-2","received_at":1700000999000,"protected":"p"}"#

    #expect(
      MediatorEnvelope.parse(first).redeliveryKey == MediatorEnvelope.parse(second).redeliveryKey)
    #expect(
      MediatorEnvelope.parse(bare1).redeliveryKey != MediatorEnvelope.parse(bare2).redeliveryKey)
  }

  // MARK: - ACK target choice

  @Test("should ACK the delivery id when the mediator issued one")
  func acksDeliveryID() {
    let target = MediatorEnvelope.ackTarget(
      deliveryID: "delivery-uuid",
      innerMessageID: "inner-msg-id"
    )

    #expect(target == "delivery-uuid")
  }

  @Test("should ACK the inner message id when the mediator issued no delivery id")
  func acksInnerIDWithoutDeliveryID() {
    let target = MediatorEnvelope.ackTarget(deliveryID: nil, innerMessageID: "inner-msg-id")

    #expect(target == "inner-msg-id")
  }

  @Test("should ACK the inner message id when the delivery id is blank")
  func acksInnerIDForBlankDeliveryID() {
    let target = MediatorEnvelope.ackTarget(deliveryID: "   ", innerMessageID: "inner-msg-id")

    #expect(target == "inner-msg-id")
  }

  @Test("should ACK the delivery id of a frame with no inner message id")
  func acksDeliveryIDWithoutInnerID() {
    let target = MediatorEnvelope.ackTarget(deliveryID: "delivery-uuid")

    #expect(target == "delivery-uuid")
  }

  @Test("should have nothing to ACK for a frame with no inner message id and no delivery id")
  func nothingToAckWithoutIDs() {
    #expect(MediatorEnvelope.ackTarget(deliveryID: nil) == nil)
  }

  @Test(
    "should have nothing to ACK for a frame with no inner message id and a blank delivery id"
  )
  func nothingToAckForBlankDeliveryID() {
    #expect(MediatorEnvelope.ackTarget(deliveryID: "   ") == nil)
  }

  // MARK: - Inbound frame parsing

  @Test("should read delivery id and unwrap json when the mediator sends both")
  func readsDeliveryIDAndUnwrapsJSON() throws {
    // Given the shape a delivery-id-aware mediator sends
    var wrapper = JSONObject()
    wrapper.put("delivery_id", "8f14e45f-ea11-4b1c-a1e1-2b1a3c4d5e6f")
    wrapper.put("json", Self.jweObject)
    let frame = try #require(wrapper.serialized())

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then
    #expect(parsed.deliveryID == "8f14e45f-ea11-4b1c-a1e1-2b1a3c4d5e6f")
    #expect(try ciphertext(of: parsed.payload) == "ciphertext-value")
  }

  @Test("should unwrap json with a null delivery id on an older mediator")
  func unwrapsJSONOnOlderMediator() throws {
    // Given today's shape, before the server change
    var wrapper = JSONObject()
    wrapper.put("json", Self.jweObject)
    let frame = try #require(wrapper.serialized())

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then
    #expect(parsed.deliveryID == nil, "An older mediator sends no delivery id")
    #expect(try ciphertext(of: parsed.payload) == "ciphertext-value")
  }

  @Test("should pass a bare JWE frame through untouched")
  func passesBareJWEThrough() throws {
    // Given server-generated frames (such as the ACK for our own messages) are bare JWEs
    let frame = jwe

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then
    #expect(parsed.deliveryID == nil)
    #expect(try ciphertext(of: parsed.payload) == "ciphertext-value")
  }

  @Test("should pass a non-JSON frame through untouched")
  func passesNonJSONThrough() {
    // Given the mediator answers a rejected handshake with plain text
    let frame = "Authentication failed: message is not a valid JWE"

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then
    #expect(parsed.deliveryID == nil)
    #expect(parsed.payload == frame)
  }

  @Test("should handle a json member that is a string rather than an object")
  func handlesStringJSONMember() throws {
    // Given base64 attachments arrive as a string in the same slot
    var wrapper = JSONObject()
    wrapper.put("delivery_id", "delivery-uuid")
    wrapper.put("json", "eyJhbGciOiJkaXIifQ")
    let frame = try #require(wrapper.serialized())

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then
    #expect(parsed.deliveryID == "delivery-uuid")
    #expect(parsed.payload == "eyJhbGciOiJkaXIifQ")
  }

  // MARK: - Redelivery key

  @Test("should key two deliveries of one stored JSON message the same")
  func keysDeliveriesOfStoredJSONTheSame() throws {
    // Given the mediator inserts a fresh delivery id beside the stored `json` object each time
    let first = #"{"json":\#(jwe),"delivery_id":"8f14e45f-0000-4000-8000-000000000001"}"#
    let second = #"{"json":\#(jwe),"delivery_id":"8f14e45f-0000-4000-8000-000000000002"}"#

    // When
    let one = MediatorEnvelope.parse(first)
    let two = MediatorEnvelope.parse(second)

    // Then two deliveries, one key, and the key is the payload that gets unpacked
    #expect(one.deliveryID != two.deliveryID)
    #expect(one.redeliveryKey == two.redeliveryKey)
    #expect(one.payload == one.redeliveryKey)
    #expect(try ciphertext(of: one.payload) == "ciphertext-value")
  }

  @Test("should key two deliveries of one stored non-object message the same")
  func keysDeliveriesOfStoredTextTheSame() {
    // Given a stored payload that is not an object arrives wrapped, delivery id first
    let first = #"{"delivery_id":"delivery-1","json":"eyJhbGciOiJkaXIifQ"}"#
    let second = #"{"delivery_id":"delivery-2","json":"eyJhbGciOiJkaXIifQ"}"#

    // When
    let one = MediatorEnvelope.parse(first)
    let two = MediatorEnvelope.parse(second)

    // Then
    #expect(one.deliveryID == "delivery-1")
    #expect(two.deliveryID == "delivery-2")
    #expect(one.redeliveryKey == "eyJhbGciOiJkaXIifQ")
    #expect(one.redeliveryKey == two.redeliveryKey)
    #expect(one.payload == "eyJhbGciOiJkaXIifQ")
  }

  @Test("should leave the delivery id out of the key of an object frame with no json member")
  func leavesDeliveryIDOutOfObjectKey() throws {
    // Given a bare JWE object that carries the delivery id among its own members
    var firstObject = Self.jweObject
    firstObject.put("delivery_id", "delivery-1")
    var secondObject = Self.jweObject
    secondObject.put("delivery_id", "delivery-2")
    let first = try #require(firstObject.serialized())
    let second = try #require(secondObject.serialized())

    // When
    let one = MediatorEnvelope.parse(first)
    let two = MediatorEnvelope.parse(second)

    // Then one key for both, the object without its delivery id
    #expect(one.deliveryID == "delivery-1")
    #expect(one.redeliveryKey == two.redeliveryKey)
    #expect(one.redeliveryKey == jwe)
    #expect(try !JSONObject(parsing: one.redeliveryKey).has("delivery_id"))

    // And the payload is still the frame exactly as it arrived
    #expect(one.payload == first)
    #expect(two.payload == second)
  }

  @Test("should key a non-JSON frame on the frame itself")
  func keysNonJSONOnFrame() {
    let frame = "eyJhbGciOiJFQ0RILUVTIn0.not-an-object"

    let parsed = MediatorEnvelope.parse(frame)

    #expect(parsed.redeliveryKey == frame)
    #expect(parsed.payload == frame)
  }

  @Test(
    "should key a frame on its text without the delivery id when org json cannot write it back"
  )
  func keysUnwritableFrameOnText() {
    // Given org.json's lenient reader takes a bare NaN as an array element (an array element
    // skips the finite-number check an object member gets), and the writer refuses it, so the
    // object with its delivery id removed cannot be written
    let frame = #"{"delivery_id":"d-1","x":[NaN]}"#

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then the frame was read as an object, and its text without the delivery id keys it
    #expect(parsed.deliveryID == "d-1")
    #expect(parsed.redeliveryKey == #"{"x":[NaN]}"#)
    #expect(parsed.payload == frame)
  }

  @Test("should pass the frame on whole when the json member cannot be written back")
  func passesFrameWithUnwritableJSONMember() {
    // Given a json member org.json's reader accepts and its writer refuses; navia-server cannot
    // send this shape, it serialises a serde_json value
    let frame = #"{"delivery_id":"d-1","json":{"x":[NaN]}}"#

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then the delivery id is read, and the frame itself is what gets unpacked and keyed
    #expect(parsed.deliveryID == "d-1")
    #expect(parsed.payload == frame)
    #expect(parsed.redeliveryKey == frame)
  }

  @Test("should keep one key across deliveries when the object cannot be written back")
  func keepsKeyForUnwritableObject() {
    // Given the same stored object, which org.json reads but cannot print, under two ids
    let first = #"{"protected":"eyJ","x":[1e999],"delivery_id":"d-1"}"#
    let second = #"{"protected":"eyJ","x":[1e999],"delivery_id":"d-2"}"#
    let leading = #"{"delivery_id":"d-3","protected":"eyJ","x":[1e999]}"#

    // When
    let one = MediatorEnvelope.parse(first)
    let two = MediatorEnvelope.parse(second)
    let three = MediatorEnvelope.parse(leading)

    // Then the delivery ids differ, the key does not, and the id is out of the key
    #expect(one.deliveryID == "d-1")
    #expect(two.deliveryID == "d-2")
    #expect(one.redeliveryKey == two.redeliveryKey)
    #expect(one.redeliveryKey == three.redeliveryKey)
    #expect(one.redeliveryKey == #"{"protected":"eyJ","x":[1e999]}"#)
    #expect(one.payload == first)
  }

  // MARK: - Frames org.json cannot read

  /// Records an issue unless org.json refuses `frame`, so each case below runs the text scan.
  private func expectUnreadable(_ frame: String, sourceLocation: SourceLocation = #_sourceLocation)
  {
    #expect(throws: JSONError.self, sourceLocation: sourceLocation) {
      try JSONObject(parsing: frame)
    }
  }

  @Test("should recover the delivery id of a queued object org json cannot read")
  func recoversDeliveryIDOfUnreadableObject() {
    // Given a stored JWE-shaped object with a top-level 1e999 member, which navia-server's
    // arbitrary_precision serde_json relays and build_delivery_frame gives a delivery id; an
    // object member that large is a number org.json refuses to hold
    let first = #"{"protected":"eyJ","ciphertext":"c","x":1e999,"delivery_id":"d-1"}"#
    let second = #"{"protected":"eyJ","ciphertext":"c","x":1e999,"delivery_id":"d-2"}"#
    expectUnreadable(first)

    // When
    let one = MediatorEnvelope.parse(first)
    let two = MediatorEnvelope.parse(second)

    // Then the mediator's delivery id is recovered, the frame goes to Navia whole, and the key
    // leaves the id out so both deliveries share it
    #expect(one.deliveryID == "d-1")
    #expect(two.deliveryID == "d-2")
    #expect(one.payload == first)
    #expect(one.redeliveryKey == #"{"protected":"eyJ","ciphertext":"c","x":1e999}"#)
    #expect(one.redeliveryKey == two.redeliveryKey)
  }

  @Test("should recover the delivery id when it leads the frame or sits among whitespace")
  func recoversLeadingOrSpacedDeliveryID() {
    // Given the member first, and the same member with whitespace around its colon
    let leading = #"{"delivery_id":"d-1","x":-1e+999}"#
    let spaced = "{ \"x\" : 1e999 ,\n  \"delivery_id\"\t:  \"d-2\" }"
    expectUnreadable(leading)
    expectUnreadable(spaced)

    // Then
    #expect(MediatorEnvelope.parse(leading).deliveryID == "d-1")
    #expect(MediatorEnvelope.parse(leading).redeliveryKey == #"{"x":-1e+999}"#)
    #expect(MediatorEnvelope.parse(spaced).deliveryID == "d-2")
  }

  @Test("should not take a delivery id from a nested object or array")
  func ignoresNestedDeliveryID() {
    // Given the key appears only below the top level
    let inObject = #"{"x":1e999,"inner":{"delivery_id":"d-nested"}}"#
    let inArray = #"{"x":1e999,"list":[{"delivery_id":"d-listed"}],"more":[["delivery_id"]]}"#
    expectUnreadable(inObject)
    expectUnreadable(inArray)

    // When
    let objectParsed = MediatorEnvelope.parse(inObject)
    let arrayParsed = MediatorEnvelope.parse(inArray)

    // Then no delivery id, and the frame is its own payload and key, as before
    #expect(objectParsed.deliveryID == nil)
    #expect(objectParsed.payload == inObject)
    #expect(objectParsed.redeliveryKey == inObject)
    #expect(arrayParsed.deliveryID == nil)
    #expect(arrayParsed.redeliveryKey == inArray)
  }

  @Test("should not take a delivery id from inside a string value")
  func ignoresDeliveryIDInsideString() {
    // Given the member spelled out inside a string, and a value that is the bare key text
    let quoted = #"{"x":1e999,"note":"\"delivery_id\":\"d-quoted\""}"#
    let keyAsValue = #"{"k":"delivery_id","x":1e999}"#
    expectUnreadable(quoted)
    expectUnreadable(keyAsValue)

    // Then
    #expect(MediatorEnvelope.parse(quoted).deliveryID == nil)
    #expect(MediatorEnvelope.parse(quoted).redeliveryKey == quoted)
    #expect(MediatorEnvelope.parse(keyAsValue).deliveryID == nil)
  }

  @Test("should recover the delivery id behind escaped quotes and braces in earlier strings")
  func recoversDeliveryIDBehindEscapes() {
    // Given strings before the real member hold escaped quotes, a backslash before a quote,
    // braces, brackets and a quoted copy of the member
    let frame =
      #"{"note":"a \"}\" { [ \\\" \"delivery_id\":\"d-fake\"","x":1e999,"delivery_id":"d-real"}"#
    expectUnreadable(frame)

    // When
    let parsed = MediatorEnvelope.parse(frame)

    // Then
    #expect(parsed.deliveryID == "d-real")
    #expect(parsed.payload == frame)
    #expect(!parsed.redeliveryKey.contains("d-real"))
  }

  @Test(
    "should not match an escaped spelling of the key, a repeated key or a value that is not a string"
  )
  func ignoresEscapedRepeatedOrNonStringKey() {
    let escaped = #"{"delivery\u005fid":"d-1","x":1e999}"#
    let repeated = #"{"delivery_id":"d-1","x":1e999,"delivery_id":"d-2"}"#
    let numeric = #"{"delivery_id":42,"x":1e999}"#
    for frame in [escaped, repeated, numeric] { expectUnreadable(frame) }

    #expect(MediatorEnvelope.parse(escaped).deliveryID == nil)
    #expect(MediatorEnvelope.parse(repeated).deliveryID == nil)
    #expect(MediatorEnvelope.parse(repeated).redeliveryKey == repeated)
    #expect(MediatorEnvelope.parse(numeric).deliveryID == nil)
  }

  @Test("should leave unreadable text that is not an object unchanged")
  func leavesUnreadableNonObjectUnchanged() {
    // Given a top-level array and plain text, each holding the member's characters
    let array = #"[1e999,{"delivery_id":"d-1"}]"#
    let text = #"not json "delivery_id":"d-1" {"#

    for frame in [array, text] {
      // When
      let parsed = MediatorEnvelope.parse(frame)

      // Then
      #expect(parsed.deliveryID == nil)
      #expect(parsed.payload == frame)
      #expect(parsed.redeliveryKey == frame)
    }
  }

  @Test("should key different stored messages apart")
  func keysDifferentMessagesApart() throws {
    var otherObject = Self.jweObject
    otherObject.put("ciphertext", "other-ciphertext")
    let other = try #require(otherObject.serialized())

    let one = MediatorEnvelope.parse(#"{"json":\#(jwe),"delivery_id":"delivery-1"}"#)
    let two = MediatorEnvelope.parse(#"{"json":\#(other),"delivery_id":"delivery-1"}"#)

    #expect(one.redeliveryKey != two.redeliveryKey)
  }

  // MARK: - Lane

  /// A bare JWE object, the shape of every direct frame of the mediator's.
  private var bareJWE: String { jwe }

  /// Queued shapes and frames that are not one JSON object: all main lane.
  private var mainLaneFrames: [String] {
    [
      #"{"delivery_id":"delivery-1","json":\#(jwe)}"#,
      #"{"delivery_id":"delivery-1","json":"packed-text"}"#,
      #"{"json":\#(jwe),"delivery_id":"delivery-1"}"#,
      #"{"json":\#(jwe)}"#,
      #"{"json":"packed-text"}"#,
      #"{"delivery_id":"delivery-1","lane":"call","age_ms":1840,"json":\#(jwe)}"#,
      // org.json refuses this whole frame, and the key is still found in the text
      #"{"protected":"eyJ","ciphertext":"c","x":1e999,"delivery_id":"delivery-1"}"#,
      // whitespace between a key and its colon
      #"{ "json" : \#(jwe) }"#,
      "{\n\t\"delivery_id\"\r\n:\"delivery-1\",\"json\":\"p\"}",
    ]
  }

  /// Bare JSON objects with neither top-level key: all control lane.
  private var controlLaneFrames: [String] {
    [
      bareJWE,
      "  \n\t\(bareJWE)",
      "{}",
      // the keys inside a nested object or array, not at the top level
      #"{"protected":"eyJ","header":{"delivery_id":"d-1","json":{}},"ciphertext":"c"}"#,
      #"{"protected":"eyJ","recipients":[{"json":"x"},{"delivery_id":"d-1"}]}"#,
      // the key's text inside a string value, escaped quotes included
      #"{"protected":"eyJ","ciphertext":"\"delivery_id\":\"d-1\""}"#,
      // a top-level string value spelled exactly like a key
      #"{"protected":"json","iv":"delivery_id","ciphertext":"c"}"#,
      // org.json refuses this frame, and the text holds neither key
      #"{"protected":"eyJ","ciphertext":"c","x":1e999}"#,
    ]
  }

  @Test("should route queued shapes to the main lane")
  func routesQueuedShapesToMain() {
    for frame in mainLaneFrames {
      #expect(MediatorEnvelope.lane(frame) == .main, "\(frame)")
    }
  }

  @Test("should route every text that is not one closed JSON object to the main lane")
  func routesNonObjectsToMain() {
    let frames = [
      "Authentication failed: message is not a valid JWE",
      "f-ack",
      "",
      "   ",
      "[\(jwe)]",
      "\"\(bareJWE)\"",
      // an object that never closes, inside a string too
      #"{"protected":"eyJ","ciphertext":"c""#,
      #"{"protected":"eyJ"#,
      #"{"protected":{"nested":[1,2,3]}"#,
    ]
    for frame in frames {
      #expect(MediatorEnvelope.lane(frame) == .main, "\(frame)")
    }
  }

  @Test("should route a bare JSON object with neither key at the top level to the control lane")
  func routesBareObjectsToControl() {
    for frame in controlLaneFrames {
      #expect(MediatorEnvelope.lane(frame) == .control, "\(frame)")
    }
  }

  @Test(
    "should leave a key spelled with escapes to the parse, which still reads it as a queued delivery"
  )
  func leavesEscapedKeysToParse() {
    let escapedDeliveryID = #"{"delivery\u005fid":"d-1","protected":"eyJ","ciphertext":"c"}"#
    let escapedJSON = #"{"js\u006fn":\#(jwe)}"#

    for frame in [escapedDeliveryID, escapedJSON] {
      #expect(MediatorEnvelope.lane(frame) == .control, "\(frame)")
      #expect(MediatorEnvelope.parse(frame).isQueuedShape, "\(frame)")
    }
    #expect(MediatorEnvelope.parse(escapedDeliveryID).deliveryID == "d-1")
  }

  @Test("should agree with the parse on every JSON object, the escaped keys aside")
  func laneAgreesWithParse() {
    for frame in mainLaneFrames {
      #expect(MediatorEnvelope.parse(frame).isQueuedShape, "\(frame)")
    }
    for frame in controlLaneFrames {
      #expect(!MediatorEnvelope.parse(frame).isQueuedShape, "\(frame)")
    }
  }

  @Test("should never throw on a frame cut anywhere")
  func neverFailsOnCutFrame() {
    let frame = #"{"delivery_id":"d\"1","json":\#(jwe),"x":[1,{"y":"\\"}]}"#
    let units = Array(frame.utf16)

    for end in 0...units.count {
      // Every cut is at an ASCII character, so each half is whole text
      let head = String(decoding: units[..<end], as: UTF16.self)
      let tail = String(decoding: units[end...], as: UTF16.self)
      _ = MediatorEnvelope.lane(head)
      _ = MediatorEnvelope.lane(tail)
      _ = MediatorEnvelope.parse(head)
      _ = MediatorEnvelope.parse(tail)
    }
  }

  // MARK: - ACK body parsing

  @Test("should read every id out of an ACK body")
  func readsEveryAckID() throws {
    var body = JSONObject()
    body.put("ids", JSONArray(["msg-1", "msg-2"]))

    #expect(MediatorEnvelope.ackIDs(try #require(body.serialized())) == ["msg-1", "msg-2"])
  }

  @Test("should return no ids when the ACK body has no ids field")
  func noIDsWithoutField() throws {
    var body = JSONObject()
    body.put("message", "cao")

    #expect(MediatorEnvelope.ackIDs(try #require(body.serialized())).isEmpty)
  }

  @Test("should return no ids when the ACK body is blank or unparseable")
  func noIDsForBlankOrUnparseable() {
    #expect(MediatorEnvelope.ackIDs("").isEmpty)
    #expect(MediatorEnvelope.ackIDs("not json at all").isEmpty)
  }

  // MARK: - Serialization trap

  /// Documents why every `to` is built with `JSONArray`.
  ///
  /// On Android, `JSONObject.put(String, Any)` has no overload for a Kotlin list, so it falls
  /// through to `String.valueOf(value)` and the recipient is written as the string
  /// `"[did:peer:…]"`. navia-server deserializes `to` as `Option<Vec<String>>`, which such a
  /// string would fail. The port's `put` has no overload for a Swift array, so that mistake does
  /// not compile here; what is left to pin is that the string Android would write stays a string
  /// on the wire, and a `JSONArray` stays an array.
  @Test("should prove a Kotlin list serializes to a string and a JSONArray does not")
  func listSerializationTrap() throws {
    let did = "did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM8ecxnYuo1Ubg2M"

    var wrong = JSONObject()
    wrong.put("to", "[\(did)]")  // what String.valueOf writes for listOf(did)
    var right = JSONObject()
    right.put("to", JSONArray([did]))

    // A round trip through the wire is what the mediator actually sees
    let wrongOnWire = try JSONObject(parsing: try #require(wrong.serialized()))
    let rightOnWire = try JSONObject(parsing: try #require(right.serialized()))

    #expect(wrongOnWire.optJSONArray("to") == nil, "A Kotlin list must not survive as an array")
    #expect(wrongOnWire.optString("to") == "[\(did)]")

    #expect(rightOnWire.optJSONArray("to")?.count == 1)
    #expect(rightOnWire.optJSONArray("to")?.optString(0) == did)
  }
}
