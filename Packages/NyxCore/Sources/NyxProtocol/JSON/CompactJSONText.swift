// serde_json's compact writer over the org.json values: the text of a body as it crosses the Navia
// FFI. A mediator frame, which org.json writes onto the wire itself, is `serialized()`'s text.

extension JSONValue {
  /// The value as compact JSON text, the form serde_json writes and Navia packs: no whitespace;
  /// `"`, `\` and the C0 controls escaped (`\b \f \n \r \t` as two bytes, the other C0 controls as
  /// `\u00XX` in lowercase hex); everything else, `/` and U+2028 included, as it is. Object members
  /// keep their order, and an absent array element is `null`.
  ///
  /// This is the text a body codec hands to Navia's `pack`. Navia parses it and packs the value, so
  /// what crosses the wire is serde_json's text of that value, with the members of each object in
  /// name order. nyx-android hands over org.json's text (`serialized()`), which also escapes `/`;
  /// both texts are the same value, so the wire bytes are the same. Its UTF-8 length is what
  /// `CompactJsonSize` counts, for the bodies the app builds, which hold no `double`.
  ///
  /// A `double` is written in Swift's shortest round-trip form (`1e+300`, where serde_json writes
  /// `1e300`), and a non-finite one as `null`, as serde_json writes it. No body the app builds
  /// holds one.
  public var compactText: String {
    var text = ""
    write(into: &text)
    return text
  }

  fileprivate func write(into text: inout String) {
    switch self {
    case .null: text += "null"
    case .bool(let value): text += value ? "true" : "false"
    case .integer(let value): text += String(value)
    case .double(let value): text += value.isFinite ? "\(value)" : "null"
    case .string(let value): writeString(value, into: &text)
    case .array(let elements):
      text += "["
      for (index, element) in elements.enumerated() {
        if index > 0 { text += "," }
        (element ?? .null).write(into: &text)
      }
      text += "]"
    case .object(let object): object.write(into: &text)
    }
  }
}

extension JSONObject {
  /// The object as compact JSON text: `JSONValue.compactText`.
  public var compactText: String {
    var text = ""
    write(into: &text)
    return text
  }

  fileprivate func write(into text: inout String) {
    text += "{"
    for (index, entry) in entries.enumerated() {
      if index > 0 { text += "," }
      writeString(entry.name, into: &text)
      text += ":"
      entry.value.write(into: &text)
    }
    text += "}"
  }
}

private let hexDigits = Array("0123456789abcdef")

private func writeString(_ value: String, into text: inout String) {
  text += "\""
  for scalar in value.unicodeScalars {
    switch scalar {
    case "\"": text += "\\\""
    case "\\": text += "\\\\"
    case "\u{08}": text += "\\b"
    case "\u{0C}": text += "\\f"
    case "\n": text += "\\n"
    case "\r": text += "\\r"
    case "\t": text += "\\t"
    case "\u{00}"..."\u{1F}":
      let code = Int(scalar.value)
      text += "\\u00"
      text.append(hexDigits[code >> 4])
      text.append(hexDigits[code & 0xF])
    default: text.unicodeScalars.append(scalar)
    }
  }
  text += "\""
}
