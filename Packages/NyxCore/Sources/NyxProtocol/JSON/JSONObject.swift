/// The port of Android's `org.json.JSONObject`: named values in the order they were first put,
/// as the `LinkedHashMap` Android's keeps them in.
///
/// Putting a name again replaces its value where the name already stands, so a document read with
/// a repeated name keeps the last value at the first one's place. Names are the same only when
/// their code units are, as for the `String` keys of Android's map: `"\u{E9}"` and `"e\u{301}"`,
/// or the Kelvin sign `"\u{212A}"` and `"K"`, which Swift's `String` equality takes for the same
/// text, name two members. A value semantics type where Android's is a reference: a change to an
/// object taken out of another one does not reach it.
public struct JSONObject: Sendable, Equatable {
  private var names: [JSONName] = []
  private var values: [JSONName: JSONValue] = [:]

  /// An empty object.
  public init() {}

  /// An object with `members` put in the order given, as `JSONObject().put(...).put(...)` builds
  /// it: a name given twice keeps its first place and its last value.
  ///
  /// - Precondition: no member is a NaN or an infinity, which `put(_:_:)` throws for.
  public init(_ members: KeyValuePairs<String, JSONValue>) {
    for (name, value) in members { self[name] = value }
  }

  /// `JSONObject(text)`: the object `text` starts with. What follows it is not read, so
  /// `{"a":1} tail` is the object `{"a":1}`.
  ///
  /// - Throws: `JSONError` when `text` does not start with an object org.json reads, or the object
  ///   holds a member that is a NaN or an infinity.
  public init(parsing text: String) throws(JSONError) {
    var tokener = JSONTokener(text)
    guard case .object(let object) = try tokener.nextValue() else {
      throw JSONError("Value is not a JSONObject")
    }
    self = object
  }

  /// The names, in their order.
  public var keys: [String] { names.map(\.text) }

  /// The number of members: `length()`.
  public var count: Int { names.count }

  /// Whether the object has no members: `length() == 0`.
  public var isEmpty: Bool { names.isEmpty }

  /// The member `name`, a `null` one included, or nil when there is none: `opt(name)`.
  ///
  /// Setting it is `put(name, value)`, which puts `name` in place or last, and setting nil is
  /// `put(name, null)`, which removes it.
  ///
  /// A NaN or an infinity, which `put(_:_:)` throws for, is dropped and leaves the object as it
  /// was, so a value copied from a peer's frame can never stop the app. Use `put(_:_:)` where the
  /// caller has to know.
  public subscript(name: String) -> JSONValue? {
    get { opt(name) }
    set {
      guard let newValue else {
        remove(name)
        return
      }
      if case .double(let number) = newValue, !number.isFinite { return }
      putChecked(name, newValue)
    }
  }

  /// `has(name)`: whether the object has a member `name`, a `null` one included.
  public func has(_ name: String) -> Bool {
    values[JSONName(name)] != nil
  }

  /// `opt(name)`: the value of `name`, or nil when there is none.
  public func opt(_ name: String) -> JSONValue? {
    values[JSONName(name)]
  }

  /// `optString(name, fallback)`: the value of `name` as text (`JSONValue` names what each kind
  /// gives: `42`, `1.0E20`, `true`, `null`, an object's JSON text), or `fallback` when there is no
  /// such member or it is an object or an array that cannot be written.
  public func optString(_ name: String, fallback: String = "") -> String {
    opt(name)?.javaString ?? fallback
  }

  /// `(opt(name) as? String)?.takeIf { it.isNotEmpty() }`, nyx-android's `optStringOrNull`: the
  /// value of `name` when it is a string that is not empty; nil when it is absent, empty, `null`
  /// or any other kind, where `optString` would write a number or a boolean as text.
  public func optNonEmptyString(_ name: String) -> String? {
    guard let value = opt(name)?.stringValue, !value.isEmpty else { return nil }
    return value
  }

  /// `getString(name)`: the value of `name` as text, as `optString(_:fallback:)` gives it, a
  /// `null` member as the word `null`.
  ///
  /// - Throws: `JSONError` `No value for <name>` when there is no such member, and org.json's type
  ///   mismatch when it is an object or an array that cannot be written, whose text libcore's
  ///   `toString()` leaves null.
  public func getString(_ name: String) throws(JSONError) -> String {
    guard let value = opt(name) else { throw JSONError("No value for \(name)") }
    guard let text = value.javaString else {
      let type = value.objectValue != nil ? "org.json.JSONObject" : "org.json.JSONArray"
      throw JSONError("Value null at \(name) of type \(type) cannot be converted to String")
    }
    return text
  }

  /// `optBoolean(name, fallback)`: the value of `name` when it is a boolean, or a string spelling
  /// `true` or `false` in any case; `fallback` otherwise.
  public func optBoolean(_ name: String, fallback: Bool = false) -> Bool {
    opt(name)?.javaBoolean ?? fallback
  }

  /// `optLong(name, fallback)`: the value of `name` as a `Long`, as libcore's `JSON.toLong` reads
  /// it: an integer as it is, a double truncated toward zero (`(long) value`), a string that
  /// `Double.parseDouble` reads, truncated the same way; `fallback` for anything else, a missing
  /// member, `null` and a boolean among them.
  public func optLong(_ name: String, fallback: Int64 = 0) -> Int64 {
    switch opt(name) {
    case .integer(let value):
      return value
    case .double(let value):
      return JavaText.toLong(value)
    case .string(let text):
      guard let value = JavaText.parseDouble(Array(text.utf16)[...]) else { return fallback }
      return JavaText.toLong(value)
    default:
      return fallback
    }
  }

  /// `optJSONObject(name)`: the value of `name` when it is an object.
  public func optJSONObject(_ name: String) -> JSONObject? {
    guard case .object(let object) = opt(name) else { return nil }
    return object
  }

  /// `optJSONArray(name)`: the value of `name` when it is an array.
  public func optJSONArray(_ name: String) -> JSONArray? {
    guard case .array(let array) = opt(name) else { return nil }
    return array
  }

  /// `put(name, value)`: sets `name` to `value`, in place when the object has it already and last
  /// otherwise.
  ///
  /// - Throws: `JSONError` for a double that is a NaN or an infinity, which org.json keeps out of
  ///   every object.
  public mutating func put(_ name: String, _ value: JSONValue) throws(JSONError) {
    if case .double(let number) = value, !number.isFinite {
      throw JSONError("Forbidden numeric value: \(JavaText.doubleToString(number))")
    }
    putChecked(name, value)
  }

  /// `put(name, value)` for a string.
  public mutating func put(_ name: String, _ value: String) {
    putChecked(name, .string(value))
  }

  /// `put(name, value)` for a boolean.
  public mutating func put(_ name: String, _ value: Bool) {
    putChecked(name, .bool(value))
  }

  /// `put(name, value)` for an `Int` or a `Long`.
  public mutating func put(_ name: String, _ value: Int64) {
    putChecked(name, .integer(value))
  }

  /// `put(name, value)` for an object.
  public mutating func put(_ name: String, _ value: JSONObject) {
    putChecked(name, .object(value))
  }

  /// `put(name, value)` for an array.
  public mutating func put(_ name: String, _ value: JSONArray) {
    putChecked(name, .array(value))
  }

  /// `remove(name)`: removes `name`, and returns the value it had.
  @discardableResult
  public mutating func remove(_ name: String) -> JSONValue? {
    let key = JSONName(name)
    guard let removed = values.removeValue(forKey: key) else { return nil }
    names.removeAll { $0 == key }
    return removed
  }

  /// `toString()`: the object as compact JSON text, as Android's org.json writes it (`/` escaped
  /// as `\/`, numbers in the JDK's form), or nil when it holds a NaN or an infinity, in an array,
  /// which org.json cannot write; Android's `toString()` then returns null.
  public func serialized() -> String? {
    JSONStringer.text(of: self)
  }

  /// The members in their order: what `keys()` and `opt(name)` give, together.
  public var entries: [(name: String, value: JSONValue)] {
    names.compactMap { name in values[name].map { (name.text, $0) } }
  }

  /// `put` of a value that cannot be a NaN or an infinity.
  private mutating func putChecked(_ name: String, _ value: JSONValue) {
    let key = JSONName(name)
    if values.updateValue(value, forKey: key) == nil {
      names.append(key)
    }
  }

  public static func == (lhs: JSONObject, rhs: JSONObject) -> Bool {
    lhs.names == rhs.names && lhs.values == rhs.values
  }
}

/// A member name, the same as another only when its code units are, as Java's `String.equals` and
/// `hashCode` have it (`JavaText.equals(_:_:)`). Swift's `String` equality and hashing go by
/// canonical equivalence instead.
private struct JSONName: Hashable, Sendable {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  static func == (lhs: JSONName, rhs: JSONName) -> Bool {
    JavaText.equals(lhs.text, rhs.text)
  }

  func hash(into hasher: inout Hasher) {
    var text = text
    text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
  }
}
