import Testing

@testable import NyxProtocol

/// `JSONObject.getString(_:)`, which the QR scanning screen reads a scanned invite with, as
/// nyx-android's `QrScanViewModel` reads it with `org.json`'s `getString`. The expected texts are
/// libcore's: `JSONObject.get` throws `No value for <name>`, and `JSON.typeMismatch` writes the
/// value through its `toString()`, which is null for an object or an array that cannot be written.
struct JSONObjectGetStringTests {
  @Test("reads a string member as it is, and any other value as optString writes it")
  func readsMembers() throws {
    let object = try JSONObject(
      parsing: #"{"did":"did:peer:2.Ez","count":42,"big":1e20,"on":true,"none":null,"o":{"a":1}}"#)

    #expect(try object.getString("did") == "did:peer:2.Ez")
    #expect(try object.getString("count") == "42")
    #expect(try object.getString("big") == "1.0E20")
    #expect(try object.getString("on") == "true")
    #expect(try object.getString("none") == "null")
    #expect(try object.getString("o") == #"{"a":1}"#)
  }

  @Test("throws No value for a missing member")
  func missingMember() throws {
    let object = try JSONObject(parsing: #"{"did":"did:peer:2.Ez"}"#)

    #expect(throws: JSONError("No value for nonce")) { try object.getString("nonce") }
  }

  @Test("throws org.json's type mismatch for an array that cannot be written")
  func unwritableArray() throws {
    // org.json's lenient reader takes a bare NaN as an array element, and its writer refuses it
    let object = try JSONObject(parsing: #"{"name":[NaN]}"#)

    #expect(object.optString("name", fallback: "fallback") == "fallback")
    let mismatch = "Value null at name of type org.json.JSONArray cannot be converted to String"
    #expect(throws: JSONError(mismatch)) { try object.getString("name") }
  }

  @Test("throws org.json's type mismatch for an object that cannot be written")
  func unwritableObject() throws {
    let object = try JSONObject(parsing: #"{"name":{"x":[NaN]}}"#)

    #expect(
      throws: JSONError(
        "Value null at name of type org.json.JSONObject cannot be converted to String")
    ) { try object.getString("name") }
  }
}
