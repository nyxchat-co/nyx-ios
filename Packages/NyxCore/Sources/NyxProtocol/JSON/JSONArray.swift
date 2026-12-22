/// The port of Android's `org.json.JSONArray`: values in order.
///
/// An element can be absent, a Java `null` rather than `JSONObject.NULL`: the reader puts one for a
/// separator with no value before it (`[,1]`, `[1,,2]`) and for a separator that closes the
/// array (`[1,]`). The writer writes it as `null`, as it writes `JSONObject.NULL`, but `optString`
/// reads it as missing. An array also takes a NaN or an infinity, which an object refuses, and
/// org.json then cannot write it (`serialized()` is nil).
///
/// It is a collection of its elements, each nil where it is absent, so `for element in array`
/// visits what `opt(index)` gives for each index in turn.
public struct JSONArray: Sendable, Equatable, RandomAccessCollection, ExpressibleByArrayLiteral {
  private var elements: [JSONValue?] = []

  /// An empty array.
  public init() {}

  /// `JSONArray(strings)`: the strings, in order.
  public init(_ strings: [String]) {
    elements = strings.map { .string($0) }
  }

  /// `JSONArray(values)`: the values, in order, each put as `put(value)` puts it.
  public init(_ values: [JSONValue]) {
    elements = values
  }

  /// The values written, in order.
  public init(arrayLiteral values: JSONValue...) {
    elements = values
  }

  /// `JSONArray(text)`: the array `text` starts with. What follows it is not read.
  ///
  /// - Throws: `JSONError` when `text` does not start with an array org.json reads.
  public init(parsing text: String) throws(JSONError) {
    var tokener = JSONTokener(text)
    guard case .array(let array) = try tokener.nextValue() else {
      throw JSONError("Value is not a JSONArray")
    }
    self = array
  }

  /// `length()`.
  public var count: Int { elements.count }

  public var startIndex: Int { 0 }

  public var endIndex: Int { elements.count }

  /// The element at `index` (in `0..<count`): nil for an absent one.
  public subscript(index: Int) -> JSONValue? {
    elements[index]
  }

  /// `opt(index)`: the element at `index`, or nil when it is absent or `index` is out of range.
  public func opt(_ index: Int) -> JSONValue? {
    elements.indices.contains(index) ? elements[index] : nil
  }

  /// `optString(index, fallback)`: the element at `index` as text, as `JSONObject.optString` reads
  /// a member, or `fallback` when it is absent, out of range, or cannot be written.
  public func optString(_ index: Int, fallback: String = "") -> String {
    opt(index)?.javaString ?? fallback
  }

  /// The element at `index` when it is a string that is not empty, as
  /// `JSONObject.optNonEmptyString` reads a member; nil otherwise, out of range included.
  public func optNonEmptyString(_ index: Int) -> String? {
    guard let value = opt(index)?.stringValue, !value.isEmpty else { return nil }
    return value
  }

  /// `optJSONObject(index)`: the element at `index` when it is an object.
  public func optJSONObject(_ index: Int) -> JSONObject? {
    guard case .object(let object) = opt(index) else { return nil }
    return object
  }

  /// `put(value)`: appends `value`, or an absent element for nil. Nothing is checked: a NaN or an
  /// infinity goes in, as on Android.
  public mutating func put(_ value: JSONValue?) {
    elements.append(value)
  }

  /// `put(value)` for a string.
  public mutating func put(_ value: String) {
    elements.append(.string(value))
  }

  /// `toString()`: the array as compact JSON text, or nil when it holds a NaN or an infinity.
  public func serialized() -> String? {
    JSONStringer.text(of: self)
  }
}
