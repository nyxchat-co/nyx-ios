/// A value of Android's org.json, the one JSON library nyx-android reads and writes both its
/// mediator WebSocket frames and its DIDComm message bodies with: the port of the values a
/// `JSONObject` member or a `JSONArray` element holds.
///
/// `JSONObject`, `JSONArray`, `JSONTokener` and `JSONStringer` port Android's own org.json (not the
/// JSON-java library of the same name): its lenient reader, which takes unquoted words, single
/// quotes, comments and `=` or `;` separators and reads numbers the JDK's way, and its writer,
/// which escapes `/` and refuses a NaN or an infinity. A frame keeps exactly the bytes nyx-android
/// gives it only when both sides read and write it the same way, so the transport code and the body
/// codecs use these types and not `JSONSerialization` or `Codable`.
///
/// A body differs from a frame only where it crosses the Navia FFI: Navia parses the text a codec
/// hands to `pack` with serde_json and packs serde_json's text of it, and `unpack` hands over
/// serde_json's text. So the same values have two more forms here, both for that text only:
/// `compactText`, serde_json's compact writer, and `JSONValue.parseStrict(_:)`, a strict RFC 8259
/// reader bounded at serde_json's depth. org.json reads every text serde_json writes as that reader
/// does.
///
/// Two strings are equal only when their code units are, as Java's `String.equals` has it
/// (`JavaText.equals(_:_:)`), and so are two objects' names, where Swift's `String` equality takes
/// canonically equivalent text for the same.
public enum JSONValue: Sendable, Equatable {
  /// A `String`: a quoted string, or a word the reader takes for one (`{a:b}` holds `"b"`).
  case string(String)

  /// A `Boolean`: `true` or `false`, in any case (`TRUE`).
  case bool(Bool)

  /// An `Integer` or a `Long`: a literal with no `.` that `Long.parseLong` reads, in octal after a
  /// leading `0` and in hexadecimal after `0x`.
  case integer(Int64)

  /// A `Double`: any other number `Double.valueOf` reads, `1e5` and `1.5f` included. A NaN or an
  /// infinity can sit in an array, but no member holds one and org.json writes none.
  case double(Double)

  /// A `JSONObject`.
  case object(JSONObject)

  /// A `JSONArray`.
  case array(JSONArray)

  /// `JSONObject.NULL`: the literal `null`, in any case.
  case null

  public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
    switch (lhs, rhs) {
    case (.string(let a), .string(let b)): JavaText.equals(a, b)
    case (.bool(let a), .bool(let b)): a == b
    case (.integer(let a), .integer(let b)): a == b
    case (.double(let a), .double(let b)): a == b
    case (.object(let a), .object(let b)): a == b
    case (.array(let a), .array(let b)): a == b
    case (.null, .null): true
    default: false
    }
  }
}

/// What Android's org.json throws as a `JSONException`: text it cannot read, a value of another
/// type than the one asked for, or a NaN or an infinity put into an object.
///
/// The message names the position, never the text, so the error can be logged.
public struct JSONError: Error, Equatable, CustomStringConvertible {
  /// What went wrong, and where.
  public let message: String

  public init(_ message: String) {
    self.message = message
  }

  public var description: String { message }
}

extension JSONValue {
  /// The string this value is, or nil for any other kind: Kotlin's `opt(name) as? String`.
  public var stringValue: String? {
    if case .string(let value) = self { value } else { nil }
  }

  /// The integer this value is, or nil for any other kind, a `double` included: Kotlin's
  /// `opt(name)` as an `Int` or a `Long`.
  public var integerValue: Int64? {
    if case .integer(let value) = self { value } else { nil }
  }

  /// The object this value is, or nil: `optJSONObject`.
  public var objectValue: JSONObject? {
    if case .object(let value) = self { value } else { nil }
  }

  /// The array this value is, or nil: `optJSONArray`.
  public var arrayValue: JSONArray? {
    if case .array(let value) = self { value } else { nil }
  }

  /// The value with `null` read as absent: `opt(name)?.takeUnless { it == JSONObject.NULL }`.
  public var nonNull: JSONValue? {
    if case .null = self { nil } else { self }
  }

  /// What `JSON.toString(value)` gives for the element, which `optString` hands back: a string as
  /// it is, a number as `Integer.toString` or `Double.toString` writes it (`1.0E20`, `100000.0`), a
  /// boolean or `null` as its word, and an object or an array as its JSON text, or nil when it
  /// cannot be written.
  var javaString: String? {
    switch self {
    case .string(let text): text
    case .bool(let value): value ? "true" : "false"
    case .integer(let value): String(value)
    case .double(let value): JavaText.doubleToString(value)
    case .object(let object): object.serialized()
    case .array(let array): array.serialized()
    case .null: "null"
    }
  }

  /// What `JSON.toBoolean(value)` gives: a boolean, or the string `true` or `false` in any case.
  var javaBoolean: Bool? {
    switch self {
    case .bool(let value): return value
    case .string(let text):
      let units = Array(text.utf16)[...]
      if JavaText.equalsIgnoringCase(units, "true") { return true }
      if JavaText.equalsIgnoringCase(units, "false") { return false }
      return nil
    default: return nil
    }
  }
}

extension JSONValue: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) {
    self = .string(value)
  }
}

extension JSONValue: ExpressibleByIntegerLiteral {
  public init(integerLiteral value: Int64) {
    self = .integer(value)
  }
}

extension JSONValue: ExpressibleByBooleanLiteral {
  public init(booleanLiteral value: Bool) {
    self = .bool(value)
  }
}

extension JSONValue: ExpressibleByArrayLiteral {
  public init(arrayLiteral elements: JSONValue...) {
    self = .array(JSONArray(elements))
  }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
  /// An object with `elements` in the order written, as `JSONObject(_:)` builds it.
  public init(dictionaryLiteral elements: (String, JSONValue)...) {
    var object = JSONObject()
    for (name, value) in elements { object[name] = value }
    self = .object(object)
  }
}
