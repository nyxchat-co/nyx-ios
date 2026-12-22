import Testing

@testable import NyxProtocol

/// The JSON layer the body codecs read and write in: the parse, the object's member order, and
/// the compact text. nyx-android uses `org.json` for this and has no tests of its own for it; the
/// expected values are `org.json`'s readings, as the Android codec tests rely on them.
struct JSONValueTests {
  // MARK: - Setting through the subscript

  @Test("drops a NaN or an infinity set through the subscript and keeps the member it had")
  func subscriptDropsNonFiniteNumbers() {
    var object = JSONObject()
    object["n"] = .integer(1)
    object["n"] = .double(.nan)
    object["m"] = .double(.infinity)
    #expect(object["n"] == .integer(1))
    #expect(!object.has("m"))
  }

  // MARK: - Numbers

  @Test(
    "reads an integer that fits an Int64 as an integer",
    arguments: [
      ("0", 0), ("-12", -12), ("9007199254740993", 9_007_199_254_740_993),
      ("9223372036854775807", Int64.max), ("-9223372036854775808", Int64.min),
    ] as [(String, Int64)]
  )
  func readsIntegers(text: String, value: Int64) throws {
    #expect(try JSONValue.parseStrict(text) == .integer(value))
  }

  @Test(
    "reads a fraction, an exponent and an integer beyond an Int64 as a double",
    arguments: [
      ("1.0", 1.0), ("1e3", 1_000), ("1E+3", 1_000), ("-0.0", -0.0), ("0.75", 0.75),
      ("9223372036854775808", 9_223_372_036_854_775_808), ("1e-400", 0),
    ] as [(String, Double)]
  )
  func readsDoubles(text: String, value: Double) throws {
    #expect(try JSONValue.parseStrict(text) == .double(value))
  }

  @Test("reads -0 as the integer 0, as org.json does")
  func readsNegativeZeroAsAnInteger() throws {
    #expect(try JSONValue.parseStrict("-0") == .integer(0))
  }

  @Test("fails an object member beyond a Double, and keeps one in an array as infinite")
  func handlesNumbersBeyondADouble() throws {
    #expect(throws: JSONParseError.self) { try JSONValue.parseStrict(#"{"n":1e999}"#) }
    #expect(try JSONValue.parseStrict("[1e999]") == [.double(.infinity)])
  }

  // MARK: - Strings

  @Test("reads every escape, a surrogate pair included")
  func readsEscapes() throws {
    #expect(
      try JSONValue.parseStrict(#""\"\\\/\b\f\n\r\té€😀""#)
        == .string("\"\\/\u{8}\u{C}\n\r\t\u{E9}\u{20AC}😀")
    )
  }

  @Test(
    "refuses text that is not strict JSON",
    arguments: [
      "", " ", "{", "[1,]", #"{"a":1,}"#, "{'a':1}", "{a:1}", "01", "-", "1.", ".5", "1e", "+1",
      "tru", "nul", "NaN", "Infinity", "\"\u{1}\"", "\"\n\"", #""\x""#, #""\u12""#, #""\ud800""#,
      #""\udc00""#, #""\ud800A""#, "1 2", "{} {}", "// c\n{}", "\"open",
    ]
  )
  func refusesNonStrictJSON(text: String) {
    #expect(throws: JSONParseError.self) { try JSONValue.parseStrict(text) }
  }

  @Test("allows the four whitespace characters around and between tokens")
  func allowsWhitespace() throws {
    #expect(try JSONValue.parseStrict(" \t\n\r{ \"a\" : [ 1 , true ] }\r\n") == ["a": [1, true]])
  }

  @Test("reads 127 levels of nesting and refuses 128, as serde_json does")
  func holdsTheDepthLimit() throws {
    let deepest = String(repeating: "[", count: 127) + String(repeating: "]", count: 127)
    let deeper = String(repeating: "[", count: 128) + String(repeating: "]", count: 128)
    let objects =
      String(repeating: #"{"a":"#, count: 128) + "1" + String(repeating: "}", count: 128)

    #expect(throws: Never.self) { try JSONValue.parseStrict(deepest) }
    #expect(throws: JSONParseError.self) { try JSONValue.parseStrict(deeper) }
    #expect(throws: JSONParseError.self) { try JSONValue.parseStrict(objects) }
  }

  @Test("names a byte offset and never any of the text in its error")
  func describesErrorsWithoutText() {
    #expect(throws: JSONParseError(offset: 6, reason: "unexpected character")) {
      try JSONValue.parseStrict(#"{"a": secret}"#)
    }
    let error = JSONParseError(offset: 6, reason: "unexpected character")
    #expect(!String(describing: error).contains("secret"))
  }

  @Test("reads a body as an object and refuses anything else")
  func readsObjects() throws {
    #expect(try JSONObject.parseStrict(#"{"a":1}"#) == JSONObject(["a": 1]))
    for text in ["[]", "\"text\"", "1", "null"] {
      #expect(throws: JSONParseError.self, "\(text)") { try JSONObject.parseStrict(text) }
    }
  }

  // MARK: - Objects

  @Test("keeps members in the order they were added, and a replaced one in its place")
  func keepsMemberOrder() {
    var object = JSONObject(["b": 1, "a": 2, "c": 3])
    object["a"] = 20
    object["d"] = 4

    #expect(object.keys == ["b", "a", "c", "d"])
    #expect(object.compactText == #"{"b":1,"a":20,"c":3,"d":4}"#)
  }

  @Test("removes a member set to nil, as put(name, null) does, and keeps one set to null")
  func removesNilMembers() {
    var object = JSONObject(["a": 1, "b": 2])
    object["a"] = nil
    object["c"] = .null

    #expect(object.keys == ["b", "c"])
    #expect(object.has("c"))
    #expect(!object.has("a"))
    #expect(object.compactText == #"{"b":2,"c":null}"#)
  }

  @Test("keeps apart names that differ in their code units only, as org.json's map does")
  func keepsCanonicallyEquivalentNamesApart() throws {
    let object = try JSONObject.parseStrict("{\"\u{E9}\":1,\"e\u{301}\":2}")

    #expect(object.count == 2)
    #expect(object["\u{E9}"] == 1)
    #expect(object["e\u{301}"] == 2)
  }

  @Test("reads a duplicate member name at its first position with its last value")
  func readsDuplicateNames() throws {
    let object = try JSONObject.parseStrict(#"{"a":1,"b":2,"a":3}"#)

    #expect(object.keys == ["a", "b"])
    #expect(object["a"] == 3)
  }

  @Test("reads 127 levels of nesting, the most serde_json writes, and refuses a 128th")
  func boundsTheDepth() throws {
    func nested(_ depth: Int) -> String {
      String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    }
    #expect(JSONValue.strictMaxDepth == 127)
    #expect(throws: Never.self) { try JSONValue.parseStrict(nested(127)) }
    #expect(throws: JSONParseError.self) { try JSONValue.parseStrict(nested(128)) }
    #expect(throws: JSONParseError.self) {
      try JSONValue.parseStrict(
        String(repeating: "{\"a\":", count: 128) + "1" + String(repeating: "}", count: 128))
    }
  }

  // MARK: - Compact text

  @Test("writes the compact form serde_json writes, / and U+2028 as they are")
  func writesTheCompactForm() {
    let value: JSONValue = [
      "s": .string("a/b \u{2028} \u{7F} \"q\" \\ \u{8}\u{C}\n\r\t \u{0}\u{1F} é😀"),
      "n": [0, -1, .integer(Int64.max), .double(0.5), .double(.infinity)],
      "b": [true, false, .null],
      "o": [:],
    ]

    #expect(
      value.compactText
        == "{\"s\":\"a/b \u{2028} \u{7F} \\\"q\\\" \\\\ \\b\\f\\n\\r\\t \\u0000\\u001f é😀\","
        + "\"n\":[0,-1,9223372036854775807,0.5,null],\"b\":[true,false,null],\"o\":{}}"
    )
  }

  @Test("reads back what it writes")
  func roundTrips() throws {
    let value: JSONValue = [
      "text": "line\nwith \u{0} and 😀",
      "list": [1, -2, true, .null, ["nested": "x"]],
    ]

    #expect(try JSONValue.parseStrict(value.compactText) == value)
  }
}

/// The text rules of Android's `org.json` and Kotlin's strings in `AndroidText`.
struct AndroidTextTests {
  @Test("reads any value as text, as optString does")
  func readsValuesAsOptString() {
    let cases: [(JSONValue?, String?)] = [
      (nil, nil),
      ("text", "text"),
      (.null, "null"),
      (true, "true"),
      (false, "false"),
      (7, "7"),
      (-9_007_199_254_740_993, "-9007199254740993"),
      (.double(1.5), "1.5"),
      (.double(-0.0), "-0.0"),
      (.double(100), "100.0"),
      (.double(1e7), "1.0E7"),
      (.double(1.25e-5), "1.25E-5"),
      (.double(0.001), "0.001"),
      (.double(1e300), "1.0E300"),
      (["a/b", 1, .double(2.0), .double(-0.0), .double(1.5)], #"["a\/b",1,2,-0,1.5]"#),
      // Android's org.json writes U+2028 as it is: org_json_fixture.json, from Android's own jar
      (["k": "\u{2028}\u{1}"], "{\"k\":\"\u{2028}\\u0001\"}"),
      // An object or array org.json cannot write gives the fallback, however deep the NaN sits
      (["k": [.double(.nan)]], nil),
      ([["k": [.double(.infinity)]]], nil),
    ]
    for (value, text) in cases {
      #expect(AndroidText.optString(value) == text, "\(String(describing: value))")
    }
  }

  @Test("reads any value as a Long, as optLong does")
  func readsLongs() throws {
    let object = try JSONObject(
      parsing: """
        {"integer": 1700000000000, "double": -2.9, "huge": 1e300, "string": " 42.7 ", \
        "hex": "0x1p4", "hexWithoutExponent": "0x10", "word": "soon", "bool": true, \
        "null": null, "object": {}}
        """)
    #expect(object.optLong("integer") == 1_700_000_000_000)
    // (long) value: toward zero, and the type's bound past its range
    #expect(object.optLong("double") == -2)
    #expect(object.optLong("huge") == Int64.max)
    // Double.parseDouble trims the string and reads Java's literals, a hexadecimal one included
    #expect(object.optLong("string") == 42)
    #expect(object.optLong("hex") == 16)
    #expect(object.optLong("hexWithoutExponent", fallback: -1) == -1)
    #expect(object.optLong("word", fallback: 7) == 7)
    #expect(object.optLong("bool", fallback: 7) == 7)
    #expect(object.optLong("null", fallback: 7) == 7)
    #expect(object.optLong("object", fallback: 7) == 7)
    #expect(object.optLong("missing") == 0)
  }

  @Test("writes a Double as Java's Double.toString does")
  func writesJavaDoubles() {
    let cases: [(Double, String)] = [
      (0, "0.0"), (1, "1.0"), (-2.5, "-2.5"), (9_999_999, "9999999.0"), (10_000_000, "1.0E7"),
      (0.001, "0.001"), (0.000_999, "9.99E-4"), (123.456, "123.456"), (1.0e-10, "1.0E-10"),
      (.nan, "NaN"), (.infinity, "Infinity"), (-.infinity, "-Infinity"),
      (9_223_372_036_854_775_808, "9.223372036854776E18"),
    ]
    for (number, text) in cases { #expect(JavaText.doubleToString(number) == text, "\(number)") }
  }

  @Test("treats the JVM's whitespace as blank, not U+0085, and U+001C to U+001F as blank")
  func usesKotlinWhitespace() {
    let blank = [
      "", " ", "\t\n\u{B}\u{C}\r", "\u{1C}\u{1D}\u{1E}\u{1F}", "\u{A0}", "\u{1680}", "\u{2000}",
      "\u{200A}", "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}",
    ]
    for text in blank { #expect(AndroidText.isBlank(text), "\(text.unicodeScalars.map(\.value))") }
    for text in ["\u{85}", "\u{200B}", "\u{FEFF}", "a", " a "] {
      #expect(!AndroidText.isBlank(text), "\(text.unicodeScalars.map(\.value))")
    }
  }

  @Test("cuts to UTF-16 units, dropping a split surrogate pair's first half")
  func cutsToUTF16Units() {
    #expect(AndroidText.prefix("abcdef", utf16Units: 4) == "abcd")
    #expect(AndroidText.prefix("ab", utf16Units: 4) == "ab")
    #expect(AndroidText.prefix("a😀b", utf16Units: 3) == "a😀")
    #expect(AndroidText.prefix("a😀b", utf16Units: 2) == "a")
  }

  @Test("lowercases as Kotlin's lowercase() does on Android, final sigma included")
  func lowercasesAsKotlin() {
    let cases: [(String, String)] = [
      ("EN", "en"), ("Šaptač ЦЕНТАР", "šaptač центар"), ("ß", "ß"),
      // libcore's CaseMapper: Σ is final after a cased letter, before none
      ("ΟΔΟΣ", "οδος"), ("Σ", "σ"), ("ΣΑ", "σα"), ("ΑΣ Β", "ας β"),
      // and only the neighbouring characters count
      ("Α.Σ", "α.σ"), ("ΑΣ'Β", "ας'β"),
      // A supplementary character or U+0130 hands the whole string to ICU, whose Final_Sigma
      // looks past case-ignorable characters (Python's str.lower() gives the same)
      ("Α.Σ😀", "α.ς😀"), ("ΑΣ'Β😀", "ασ'β😀"), ("ΟΔΟΣ😀", "οδος😀"), ("İΣ", "i\u{307}ς"),
    ]
    for (text, lowered) in cases {
      #expect(Array(AndroidText.lowercase(text).utf8) == Array(lowered.utf8), "\(text)")
    }
    // Swift's own rule writes σ for every Σ
    #expect(Array("ΟΔΟΣ".lowercased().utf8) == Array("οδοσ".utf8))
  }

  @Test("removes U+0000 and keeps everything else")
  func removesNul() {
    #expect(AndroidText.withoutNul("a\u{0}b\u{0}") == "ab")
    #expect(AndroidText.withoutNul("a\u{1} b") == "a\u{1} b")
    // A U+0000 that a combining mark follows, which Swift's Character view takes for one character
    #expect(Array(AndroidText.withoutNul("e\u{0}\u{301}").utf8) == Array("e\u{301}".utf8))
  }
}
