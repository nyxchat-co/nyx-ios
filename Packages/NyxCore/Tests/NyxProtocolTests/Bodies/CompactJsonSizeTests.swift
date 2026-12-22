import Testing

@testable import NyxProtocol

/// `CompactJsonSize`: the four compact-size cases of nyx-android's `AttachmentDescriptorCodecTest`
/// (nyx-android has no `CompactJsonSizeTest` of its own), under their test names, and the text
/// `JSONValue.compactText` writes, whose length it is.
struct CompactJsonSizeTests {
  /// Written the way serde_json writes compact JSON: only `"`, `\` and the C0 controls are
  /// escaped, and DEL and U+2028 travel as themselves.
  static let compactTexts = [
    "{\"a\":\"quote\\\" backslash\\\\ slash/ newline\\n tab\\t ctrl\\u0001 del\u{7F}\"}",
    "{\"é\":\"€😀\",\"line\":\"\u{2028}\",\"n\":-12,\"t\":true,\"f\":false,\"z\":null}",
    "{\"nested\":{\"list\":[1,[2,{\"x\":\"y\"}],[]],\"empty\":{}},\"big\":9007199254740993}",
    "{}",
  ]

  @Test("should measure a body as its compact UTF-8 form", arguments: compactTexts)
  func measuresTheCompactForm(text: String) throws {
    #expect(
      CompactJsonSize.of(try JSONObject.parseStrict(text), limit: 1_000_000) == text.utf8.count)
  }

  @Test("writes the compact form serde_json writes", arguments: compactTexts)
  func writesTheCompactForm(text: String) throws {
    #expect(try JSONObject.parseStrict(text).compactText == text)
  }

  @Test("should stop measuring once a body passes the limit")
  func stopsPastTheLimit() throws {
    let text = #"{"a":"\#(String(repeating: "x", count: 1_000))"}"#

    #expect(CompactJsonSize.of(try JSONObject.parseStrict(text), limit: 100) > 100)
  }

  /// A fraction, an exponent and an integer beyond an `Int64` are read as a `Double`, whose text is
  /// not the one that arrived: 1 followed by 300 zeros comes back as 1e+300.
  @Test(
    "should count a number org json does not keep as written as over the limit",
    arguments: [
      #"{"ratio":0.75}"#,
      #"{"n":1\#(String(repeating: "0", count: 300))}"#,
      #"{"list":[1e3]}"#,
      #"{"nested":{"x":-0.0}}"#,
    ]
  )
  func countsADoubleAsOverTheLimit(text: String) throws {
    #expect(CompactJsonSize.of(try JSONObject.parseStrict(text), limit: 1_000_000) > 1_000_000)
  }

  @Test("counts each escape and each UTF-8 width as serde_json writes it")
  func countsEscapesAndWidths() {
    let cases: KeyValuePairs<String, Int> = [
      "\"": 2, "\\": 2, "\u{8}": 2, "\u{C}": 2, "\n": 2, "\r": 2, "\t": 2, "\u{0}": 6, "\u{1F}": 6,
      "/": 1, "\u{7F}": 1, "é": 2, "€": 3, "\u{2028}": 3, "😀": 4,
    ]
    for (text, width) in cases {
      let object = JSONObject(["": .string(text)])
      // `{"":""}` is seven bytes around the text
      #expect(
        CompactJsonSize.of(object, limit: 100) == 7 + width,
        "\(text.unicodeScalars.first?.value ?? 0)")
      #expect(object.compactText.utf8.count == 7 + width)
    }
  }

  #if os(macOS)
    @Test("should refuse a limit with no number above it")
    func refusesALimitWithNoNumberAboveIt() async {
      await #expect(processExitsWith: .failure) {
        _ = CompactJsonSize.of(JSONObject(), limit: Int.max)
      }
      await #expect(processExitsWith: .failure) {
        _ = CompactJsonSize.of(JSONObject(), limit: -1)
      }
    }
  #endif
}
