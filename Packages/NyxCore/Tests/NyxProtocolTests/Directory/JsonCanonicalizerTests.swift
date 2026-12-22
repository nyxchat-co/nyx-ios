import CryptoKit
import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// `JsonCanonicalizer`, the byte-for-byte agreement with the Rust signer: the port of nyx-android's
/// `JsonCanonicalizerTest`, case for case, then the rules the Swift port has to keep on its own.
///
/// The signature covers canonical bytes, so any disagreement between the implementations shows up
/// as "every directory fails to verify", with no clue as to why. The fixture cases are the same
/// vector `navia-server`'s test suite checks; the hand-written ones pin the individual rules so a
/// regression names the rule it broke. Text is compared by its UTF-8 bytes, never with `String`
/// equality, which takes canonically equivalent text for the same.
struct JsonCanonicalizerTests {
  // MARK: - The shared cross-implementation vector

  @Test("should produce the fixture bytes when canonicalising the directory without its signature")
  func canonicalisesTheDirectory() throws {
    // Given the signed document with `sig` removed, which is what the signer signed over
    var document = try DirectoryFixture.directorySigned()
    document.remove("sig")

    // When
    let canonical = try JsonCanonicalizer.canonicalize(document)

    // Then the bytes match the vector exactly, not merely the parsed value
    #expect(canonical == Data(try DirectoryFixture.directoryCanonical().utf8))
    #expect(sha256Hex(canonical) == (try DirectoryFixture.directoryCanonicalSha256()))
  }

  @Test(
    "should produce the fixture bytes when canonicalising the single entry without its signature")
  func canonicalisesTheEntry() throws {
    var document = try DirectoryFixture.entrySigned()
    document.remove("sig")

    let canonical = try JsonCanonicalizer.canonicalize(document)

    #expect(canonical == Data(try DirectoryFixture.entryCanonical().utf8))
  }

  // MARK: - Key ordering

  @Test("should sort object keys by UTF-16 code units")
  func sortsKeys() throws {
    // Given keys deliberately inserted out of order, mixing case and digits
    var document = JSONObject()
    document["b"] = 1
    document["A"] = 2
    document["a"] = 3
    document["B"] = 4
    document["0"] = 5
    document["_"] = 6

    // Then uppercase sorts before lowercase and '_' (0x5F) before 'a' (0x61)
    #expect(try canonicalBytes(document) == Array(#"{"0":5,"A":2,"B":4,"_":6,"a":3,"b":1}"#.utf8))
  }

  @Test("should sort nested object keys independently of their parent")
  func sortsNestedKeys() throws {
    var inner = JSONObject()
    inner["b"] = 1
    inner["a"] = 2
    var document = JSONObject()
    document.put("z", inner)
    document["a"] = 3

    #expect(try canonicalBytes(document) == Array(#"{"a":3,"z":{"a":2,"b":1}}"#.utf8))
  }

  // MARK: - String escaping

  @Test("should escape only quote backslash and the named control characters")
  func escapesNamedCharacters() throws {
    // Given a string holding every character the grammar gives a named escape
    var document = JSONObject()
    document.put("s", "q:\" b:\\ f:\u{0C} n:\n r:\r t:\t bs:\u{08}")

    #expect(
      try canonicalBytes(document) == Array(#"{"s":"q:\" b:\\ f:\f n:\n r:\r t:\t bs:\b"}"#.utf8))
  }

  @Test("should escape other control characters as lowercase four-digit sequences")
  func escapesOtherControlCharacters() throws {
    // Given control characters with no named escape, at both ends of the range
    var document = JSONObject()
    document.put("s", "\u{0}\u{1}\u{1F}")

    // Then lowercase hex, four digits, always
    #expect(try canonicalBytes(document) == Array(#"{"s":"\u0000\u0001\u001f"}"#.utf8))
  }

  @Test("should leave non-ASCII and HTML-significant characters literal")
  func leavesNonASCIILiteral() throws {
    // Given text a naive escaper would mangle: Cyrillic, diacritics, an em dash, a tick, and the
    // three characters HTML-oriented encoders like to escape
    var document = JSONObject()
    document.put("s", "Šaptač Центар — ✓ & < >")

    // Then everything is written as-is and encoded as UTF-8
    #expect(try canonicalBytes(document) == Array(#"{"s":"Šaptač Центар — ✓ & < >"}"#.utf8))
  }

  @Test("should escape a key the same way it escapes a value")
  func escapesKeys() throws {
    var document = JSONObject()
    document["a\"b"] = 1

    #expect(try canonicalBytes(document) == Array(#"{"a\"b":1}"#.utf8))
  }

  // MARK: - Values

  @Test("should write literals and integers without whitespace")
  func writesLiteralsAndIntegers() throws {
    var document = JSONObject()
    document.put("t", true)
    document.put("f", false)
    try document.put("n", .null)
    document["i"] = 90
    document["neg"] = -7
    document["big"] = 9_007_199_254_740_993
    document.put("arr", JSONArray([1, 2, 3]))
    document.put("empty", JSONArray())

    #expect(
      try canonicalBytes(document)
        == Array(
          #"{"arr":[1,2,3],"big":9007199254740993,"empty":[],"f":false,"i":90,"n":null,"neg":-7,"t":true}"#
            .utf8)
    )
  }

  @Test("should reject a non-integral number")
  func rejectsAFloat() throws {
    // Given a document with a float, which the directory grammar forbids outright
    let document = try JSONObject(parsing: #"{"rate":1.5}"#)

    let failure = #expect(throws: JsonCanonicalizationError.self) {
      try JsonCanonicalizer.canonicalize(document)
    }
    #expect(failure?.description.contains("integers only") == true)
  }

  @Test("should reject a number too large to be an integer")
  func rejectsAHugeNumber() throws {
    // Given a value org.json can only represent as a Double
    let document = try JSONObject(parsing: #"{"huge":99999999999999999999}"#)

    #expect(throws: JsonCanonicalizationError.nonIntegralNumber) {
      try JsonCanonicalizer.canonicalize(document)
    }
  }

  // MARK: - What the Swift port keeps on its own

  @Test("sorts by UTF-16 code units where Swift's String order goes by Unicode scalars")
  func sortsByCodeUnitsNotScalars() throws {
    // U+1F600 is the surrogate pair D83D DE00, below U+E000 in UTF-16 and above it as a scalar
    var document = JSONObject()
    document["\u{E000}"] = 1
    document["😀"] = 2

    #expect(try canonicalBytes(document) == Array("{\"😀\":2,\"\u{E000}\":1}".utf8))
  }

  @Test("keeps canonically equivalent names apart and orders them by their code units")
  func keepsEquivalentNamesApart() throws {
    // org.json keeps "é" and "e" + U+0301 as two members; "e" (0x65) sorts before U+00E9
    let document = try JSONObject(parsing: "{\"\u{E9}\":1,\"e\u{301}\":2}")

    let canonical = try JsonCanonicalizer.canonicalize(document)

    #expect(canonical == Data("{\"e\u{301}\":2,\"\u{E9}\":1}".utf8))
  }

  @Test("writes an absent array element as null, as Kotlin writes the Java null there")
  func writesAbsentElementsAsNull() throws {
    let document = try JSONObject(parsing: #"{"a":[1,,2]}"#)

    #expect(try canonicalBytes(document) == Array(#"{"a":[1,null,2]}"#.utf8))
  }

  @Test("writes every integer org.json reads in plain decimal")
  func writesIntegersAsOrgJSONReadsThem() throws {
    // Hexadecimal after 0x, octal after 0, -0 as 0, and the ends of the Long range
    let document = try JSONObject(
      parsing: #"{"h":0x1F,"o":010,"z":-0,"min":-9223372036854775808,"max":9223372036854775807}"#)

    #expect(
      try canonicalBytes(document)
        == Array(#"{"h":31,"max":9223372036854775807,"min":-9223372036854775808,"o":8,"z":0}"#.utf8)
    )
  }

  @Test(
    "rejects every number org.json reads as a double, nested anywhere",
    arguments: [
      #"{"e":1e5}"#, #"{"f":1.0}"#, #"{"a":[[NaN]]}"#, #"{"o":{"i":[Infinity]}}"#,
      #"{"l":9223372036854775808}"#,
    ]
  )
  func rejectsDoublesAnywhere(text: String) throws {
    let document = try JSONObject(parsing: text)

    #expect(throws: JsonCanonicalizationError.nonIntegralNumber) {
      try JsonCanonicalizer.canonicalize(document)
    }
  }

  @Test("writes an unquoted word org.json reads as a string as that string")
  func writesUnquotedWordsAsStrings() throws {
    let document = try JSONObject(parsing: "{a:b, 'c':TRUE}")

    #expect(try canonicalBytes(document) == Array(#"{"a":"b","c":true}"#.utf8))
  }

  @Test("writes a lone surrogate escape as U+FFFD, where Android writes '?'")
  func writesLoneSurrogatesAsReplacement() throws {
    // The org.json port reads "\ud800" as U+FFFD, as a Swift string holds no lone surrogate;
    // Android keeps the surrogate and its toByteArray writes it as 0x3F. See parity.md.
    let document = try JSONObject(parsing: #"{"s":"\ud800"}"#)

    let canonical = try JsonCanonicalizer.canonicalize(document)

    #expect(Array(canonical) == Array(#"{"s":""#.utf8) + [0xEF, 0xBF, 0xBD] + Array(#""}"#.utf8))
  }

  /// The canonical bytes of `document`, to compare with the UTF-8 of the text expected.
  private func canonicalBytes(_ document: JSONObject) throws -> [UInt8] {
    Array(try JsonCanonicalizer.canonicalize(document))
  }
}

/// The SHA-256 of `bytes` in lowercase hexadecimal.
func sha256Hex(_ bytes: some DataProtocol) -> String {
  SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
}
