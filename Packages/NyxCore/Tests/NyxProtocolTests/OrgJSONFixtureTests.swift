import Foundation
import Testing

@testable import NyxProtocol

/// The org.json port against `org_json_fixture.json`, what Android's own org.json (the Android 15
/// `android-all` build Robolectric runs nyx-android's tests on) read and wrote for each input:
/// whether it reads, the text it writes back, the names in order, each value's Java type and
/// `optString`, and `Double.toString` and `numberToString` of 1,294 doubles.
struct OrgJSONFixtureTests {
  struct Fixture: Decodable {
    let objects: [ObjectCase]
    let arrays: [ArrayCase]
    let values: [ValueCase]
    let doubles: [DoubleCase]
  }

  struct Member: Decodable {
    let kind: String
    let optString: String
  }

  struct ObjectCase: Decodable {
    let input: String
    let readable: Bool
    let serialized: String?
    let keys: [String]
    let members: [Member]
  }

  struct ArrayCase: Decodable {
    let input: String
    let readable: Bool
    let serialized: String?
    let elements: [Member]
  }

  struct ValueCase: Decodable {
    let input: String
    let readable: Bool
    let kind: String?
    let serialized: String?
    let more: Bool
  }

  struct DoubleCase: Decodable {
    let bits: String
    let toString: String
    let numberToString: String
  }

  /// Whether a member's `optString` is Android's: the same text, or for a double the same double
  /// in the same layout.
  static func sameText(_ member: Member, _ expected: Member) -> Bool {
    member.kind == "double"
      ? TransportFixture.sameNumber(member.optString, expected.optString)
      : TransportFixture.sameBytes(member.optString, expected.optString)
  }

  static let fixture = Result {
    try TransportFixture.load("org_json_fixture.json", as: Fixture.self)
  }

  @Test("should read and write every object as Android's org.json does")
  func objects() throws {
    let cases = try Self.fixture.get().objects
    #expect(!cases.isEmpty)
    for fixture in cases {
      let parsed = try? JSONObject(parsing: fixture.input)
      #expect((parsed != nil) == fixture.readable, "readable: \(fixture.input)")
      guard let parsed else { continue }
      #expect(
        TransportFixture.sameJSONText(parsed.serialized(), fixture.serialized),
        "serialized: \(fixture.input)"
      )
      #expect(TransportFixture.sameBytes(parsed.keys, fixture.keys), "keys: \(fixture.input)")
      let members = parsed.keys.map {
        Member(kind: TransportFixture.kind(of: parsed.opt($0)), optString: parsed.optString($0))
      }
      #expect(members.map(\.kind) == fixture.members.map(\.kind), "kinds: \(fixture.input)")
      for (member, expected) in zip(members, fixture.members) {
        #expect(Self.sameText(member, expected), "optString: \(fixture.input)")
      }
    }
  }

  @Test("should read and write every array as Android's org.json does")
  func arrays() throws {
    let cases = try Self.fixture.get().arrays
    #expect(!cases.isEmpty)
    for fixture in cases {
      let parsed = try? JSONArray(parsing: fixture.input)
      #expect((parsed != nil) == fixture.readable, "readable: \(fixture.input)")
      guard let parsed else { continue }
      #expect(
        TransportFixture.sameJSONText(parsed.serialized(), fixture.serialized),
        "serialized: \(fixture.input)"
      )
      let elements = (0..<parsed.count).map {
        Member(kind: TransportFixture.kind(of: parsed[$0]), optString: parsed.optString($0))
      }
      #expect(elements.map(\.kind) == fixture.elements.map(\.kind), "kinds: \(fixture.input)")
      for (element, expected) in zip(elements, fixture.elements) {
        #expect(Self.sameText(element, expected), "optString: \(fixture.input)")
      }
    }
  }

  @Test("should read every value, and stop where Android's JSONTokener stops")
  func values() throws {
    let cases = try Self.fixture.get().values
    #expect(!cases.isEmpty)
    for fixture in cases {
      var tokener = JSONTokener(fixture.input)
      let value = try? tokener.nextValue()
      #expect((value != nil) == fixture.readable, "readable: \(fixture.input)")
      guard let value else { continue }
      var wrapper = JSONArray()
      wrapper.put(value)
      #expect(TransportFixture.kind(of: value) == fixture.kind, "kind: \(fixture.input)")
      #expect(
        TransportFixture.sameJSONText(wrapper.serialized(), fixture.serialized),
        "serialized: \(fixture.input)"
      )
      #expect(tokener.hasMore == fixture.more, "more: \(fixture.input)")
    }
  }

  @Test("should write every double in the JDK's layout, as the same double")
  func doubles() throws {
    let cases = try Self.fixture.get().doubles
    #expect(cases.count > 1_000)
    for fixture in cases {
      let bits = try #require(UInt64(fixture.bits, radix: 16))
      let value = Double(bitPattern: bits)
      let text = JavaText.doubleToString(value)
      let number = try #require(JSONStringer.numberText(value))
      #expect(TransportFixture.sameNumber(text, fixture.toString), "toString of \(fixture.bits)")
      #expect(
        TransportFixture.sameNumber(number, fixture.numberToString),
        "numberToString of \(fixture.bits)"
      )
    }
  }

  @Test("should write the shortest digits where JDK 17 writes others, in the same layout")
  func knownDigitDifference() {
    // JDK 17's FloatingDecimal writes 9.243699999999999E20, and both read back as the same double
    #expect(JavaText.doubleToString(9.2437e20) == "9.2437E20")
    #expect(TransportFixture.sameNumber("9.2437E20", "9.243699999999999E20"))
    #expect(JavaText.doubleToString(.leastNonzeroMagnitude) == "5.0E-324")
    #expect(TransportFixture.sameNumber("5.0E-324", "4.9E-324"))
    #expect(!TransportFixture.sameNumber("1.0E7", "10000000.0"))
  }

  @Test("should compare text by its bytes, never by canonical equivalence")
  func comparesBytes() {
    #expect(!TransportFixture.sameBytes("\u{E9}", "e\u{301}"))
    #expect(!TransportFixture.sameBytes("\u{212A}", "K"))
    #expect(!TransportFixture.sameBytes(["\u{37E}"], [";"]))
    #expect(!TransportFixture.sameJSONText(#"{"\#u{E9}":1.5}"#, #"{"e\#u{301}":1.5}"#))
    #expect(!TransportFixture.sameJSONText(#"["\#u{1FEF}"]"#, #"["`"]"#))
    #expect(
      TransportFixture.sameJSONText(#"{"\#u{E9}":9.2437E20}"#, #"{"\#u{E9}":9.243699999999999E20}"#)
    )
  }
}

/// Names and strings told apart by their code units, as Android's org.json tells them apart with
/// Java's `String.equals`, where Swift's `String` equality takes canonically equivalent text for
/// the same.
struct JSONCodeUnitTests {
  @Test("should keep canonically equivalent names as two members, each under its own spelling")
  func keepsEquivalentNamesApart() throws {
    var object = JSONObject()
    object.put("\u{E9}", Int64(1))
    object.put("e\u{301}", Int64(2))
    object.put("\u{212A}", Int64(3))
    object.put("K", Int64(4))
    object.put("\u{E9}", Int64(5))

    #expect(object.count == 4)
    #expect(
      object.keys.map(\.unicodeScalars).map(Array.init) == [
        ["\u{E9}"], ["e", "\u{301}"], ["\u{212A}"], ["K"],
      ])
    #expect(object.opt("\u{E9}") == .integer(5))
    #expect(object.opt("e\u{301}") == .integer(2))
    #expect(object.opt("\u{212A}") == .integer(3))
    #expect(object.opt("K") == .integer(4))
    let written = try #require(object.serialized())
    #expect(
      TransportFixture.sameBytes(written, "{\"\u{E9}\":5,\"e\u{301}\":2,\"\u{212A}\":3,\"K\":4}"))
  }

  @Test("should find, read and remove a member only by the spelling it was put under")
  func findsOnlyTheSameSpelling() throws {
    var object = try JSONObject(parsing: #"{"\u212a":"kelvin","caf\u00e9":1}"#)

    #expect(object.has("\u{212A}") && !object.has("K"))
    #expect(object.opt("K") == nil && object.optString("K", fallback: "none") == "none")
    #expect(!object.has("cafe\u{301}") && object.optJSONObject("cafe\u{301}") == nil)
    #expect(object.remove("K") == nil && object.remove("cafe\u{301}") == nil)
    #expect(object.count == 2)
    #expect(object.remove("\u{212A}") == .string("kelvin"))
    #expect(object.keys.map(\.unicodeScalars).map(Array.init) == [["c", "a", "f", "\u{E9}"]])
  }

  @Test("should tell strings, arrays and objects apart by their code units")
  func equalityComparesCodeUnits() throws {
    #expect(JSONValue.string("\u{E9}") != .string("e\u{301}"))
    #expect(JSONValue.string("\u{E9}") == .string("\u{E9}"))
    #expect(JSONArray(["\u{212A}"]) != JSONArray(["K"]))
    #expect(try JSONObject(parsing: #"{"\u00e9":1}"#) != JSONObject(parsing: #"{"e\u0301":1}"#))
    #expect(try JSONObject(parsing: #"{"a":"\u037e"}"#) != JSONObject(parsing: #"{"a":";"}"#))
    #expect(try JSONObject(parsing: #"{"\u00e9":1}"#) == JSONObject(parsing: "{\"\u{E9}\":1}"))
  }
}

/// The two rules the port adds to Android's org.json: text nested deeper than
/// `JSONTokener.maxNestingDepth` is refused, so a frame cannot overflow the reader's stack, and so
/// is text with more objects and arrays than `JSONTokener.maxContainers`.
struct JSONNestingTests {
  /// `depth` objects, each holding an array, around nothing, `{"a":[{"a":[...]}]}`.
  private func nested(_ depth: Int) -> String {
    String(repeating: #"{"a":["#, count: depth / 2) + String(repeating: "]}", count: depth / 2)
  }

  /// `body`'s result, run on a thread with the 512 KiB stack of a secondary thread.
  private func onSmallStack<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async
    -> Value
  {
    await withCheckedContinuation { continuation in
      let thread = Thread { continuation.resume(returning: body()) }
      thread.stackSize = 512 * 1_024
      thread.start()
    }
  }

  @Test("should read and write text nested as deep as the limit on a small stack")
  func readsTextAtTheLimit() async {
    let text = nested(JSONTokener.maxNestingDepth)

    let written = await onSmallStack { (try? JSONObject(parsing: text))?.serialized() }

    #expect(written == text)
  }

  @Test("should read as many objects and arrays as the limit, wherever they are, and no more")
  func boundsTheContainers() throws {
    let half = Array(repeating: "{}", count: JSONTokener.maxContainers / 2 - 1)
      .joined(separator: ",")

    let read = try JSONArray(parsing: "[[\(half)],\(half)]")

    #expect(read.count == JSONTokener.maxContainers / 2)
    let isRead = (try? JSONArray(parsing: "[[\(half)],\(half),[]]")) != nil
    #expect(!isRead)
  }

  @Test("should refuse text nested deeper than the limit, and key such a frame on its text")
  func refusesTextBeyondTheLimit() async {
    let text = nested(JSONTokener.maxNestingDepth + 2)
    let frame = #"{"delivery_id":"d-1","json":\#(text)}"#

    let readable = await onSmallStack { (try? JSONObject(parsing: text)) != nil }
    let inbound = MediatorEnvelope.parse(frame)

    #expect(!readable)
    // The frame goes to the unpack whole, keyed on its text without the delivery id
    #expect(inbound.deliveryID == "d-1")
    #expect(inbound.payload == frame)
    #expect(inbound.redeliveryKey == #"{"json":\#(text)}"#)
    #expect(InboundMessageJson.bodyValue(text) == .string(text))
  }
}

/// `optLong` as Android's org.json reads a member through `JSON.toLong`, which the whistle and
/// directory records read their times with.
struct JSONOptLongTests {
  @Test("should read an integer as it is, and a double or a numeric string cast to a long")
  func readsNumbers() throws {
    let object = try JSONObject(
      parsing: #"{"i":1700000000000,"d":1.9,"n":-2.5,"s":"42","e":"1e3","t":" 7 ","h":"0x10p0"}"#)

    #expect(object.optLong("i") == 1_700_000_000_000)
    #expect(object.optLong("d") == 1)
    #expect(object.optLong("n") == -2)
    #expect(object.optLong("s") == 42)
    #expect(object.optLong("e") == 1_000)
    #expect(object.optLong("t") == 7)
    #expect(object.optLong("h") == 16)
  }

  @Test("should cast NaN to zero and an infinity or a double past the range to the long's bound")
  func castsLikeJava() throws {
    let object = try JSONObject(parsing: #"{"nan":"NaN","inf":"-Infinity","big":1e30}"#)

    #expect(object.optLong("nan", fallback: 9) == 0)
    #expect(object.optLong("inf") == .min)
    #expect(object.optLong("big") == .max)
  }

  @Test("should give the fallback for a missing member, a word, a boolean, null and a structure")
  func fallsBack() throws {
    let object = try JSONObject(
      parsing: #"{"w":"soon","b":true,"z":null,"o":{},"a":[1],"x":""}"#)

    for name in ["missing", "w", "b", "z", "o", "a", "x"] {
      #expect(object.optLong(name, fallback: -7) == -7, "\(name)")
    }
    #expect(object.optLong("missing") == 0)
  }
}

/// `optNonEmptyString`, nyx-android's `optStringOrNull`, which the whistle bodies and records read
/// their texts with.
struct JSONOptNonEmptyStringTests {
  @Test("should read a non-empty string as it is, whitespace included")
  func readsStrings() throws {
    let object = try JSONObject(parsing: #"{"s":"nonce","w":" ","u":"e\u0301"}"#)
    let array = try JSONArray(parsing: #"["did:peer:2.a",""]"#)

    #expect(object.optNonEmptyString("s") == "nonce")
    #expect(object.optNonEmptyString("w") == " ")
    #expect(object.optNonEmptyString("u").map { Array($0.utf8) } == Array("e\u{301}".utf8))
    #expect(array.optNonEmptyString(0) == "did:peer:2.a")
  }

  @Test("should give nil for an absent or empty member, null, a number, a boolean or a structure")
  func givesNil() throws {
    let object = try JSONObject(
      parsing: #"{"x":"","z":null,"n":7,"b":true,"o":{},"a":["s"]}"#)
    let array = try JSONArray(parsing: #"["",null,7]"#)

    for name in ["missing", "x", "z", "n", "b", "o", "a"] {
      #expect(object.optNonEmptyString(name) == nil, "\(name)")
    }
    for index in [-1, 0, 1, 2, 3] {
      #expect(array.optNonEmptyString(index) == nil, "\(index)")
    }
  }
}
