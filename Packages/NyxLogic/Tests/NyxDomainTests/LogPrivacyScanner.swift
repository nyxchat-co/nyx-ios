import Foundation

/// A lexical scan of Swift source for the strings that could put an error's text in a log, a banner
/// or a state: what `LogPrivacyGuardTests` runs over every source of the app.
///
/// A small lexer first blanks comments and then, in a second copy, string literals too, so that
/// a log call is found in code alone and its arguments are read from the text that keeps its
/// strings. The lexer follows Swift's string syntax: raw strings (`#"…"#`), multi-line strings,
/// escapes, and interpolations that hold strings of their own.
struct LogPrivacyScanner {
  /// What a source did that the guard forbids.
  struct Finding: Hashable, CustomStringConvertible {
    enum Rule: String {
      /// A log call hands the error over by its `error:` argument, which folds its text in.
      case errorArgument
      /// A string interpolates an error, or one of its text properties, as it is.
      case bareError
      /// A string reflects an error through `String(describing:)` or `String(reflecting:)`.
      case reflectedError
      /// A log call writes `throwableMessage(_:)`, the error's own message, in an interpolation or
      /// not.
      case thrownMessage
      /// A string, or a log call, reads Navia's own message through `failureMessage(of:)` or
      /// `naviaMessage(of:)`.
      case naviaMessage
      /// An interpolation is `privacy: .public` without being a type name, a count, an enum's
      /// name or fixed text.
      case publicPrivacy
      /// Code reads `localizedDescription`, whose text the system or a framework writes.
      case localizedDescription
      /// A `Diag.event(` call that carries a string: an event is a code and integers.
      case diagText
    }

    let rule: Rule
    let file: String
    let line: Int
    /// The offending interpolation, call argument or property.
    let text: String

    var description: String { "\(file):\(line) [\(rule.rawValue)] \(text)" }
  }

  /// What one source came to.
  struct Result {
    var findings: [Finding] = []
    /// The log calls found in it.
    var logCalls = 0
  }

  static func scan(_ source: String, file: String) -> Result {
    var masker = SwiftMasker(Array(source.utf8))
    masker.run()
    let plain = masker.plain
    let codeText = String(decoding: masker.code, as: UTF8.self)
    var result = Result()
    func add(_ rule: Finding.Rule, at offset: Int, _ text: String) {
      let line = plain[0..<min(offset, plain.count)].reduce(1) { $1 == 10 ? $0 + 1 : $0 }
      result.findings.append(Finding(rule: rule, file: file, line: line, text: text))
    }

    // Every interpolation of every string: the text of a banner or a state reads as it is
    for found in interpolations(in: plain[...], base: 0) {
      let (value, privacy) = split(found.expression)
      if isBareError(value) { add(.bareError, at: found.offset, value) }
      if reflectsError(value) { add(.reflectedError, at: found.offset, value) }
      if readsNaviaMessage(value) { add(.naviaMessage, at: found.offset, value) }
      if value.contains("localizedDescription") {
        add(.localizedDescription, at: found.offset, "localizedDescription")
      }
      if privacy == ".public", !isSafeForPublic(value) {
        add(.publicPrivacy, at: found.offset, value)
      }
    }

    // `localizedDescription`, in code outside strings; the ones inside an interpolation are above
    var searchFrom = codeText.startIndex
    while let range = codeText.range(
      of: "localizedDescription", range: searchFrom..<codeText.endIndex)
    {
      add(
        .localizedDescription,
        at: codeText.utf8.distance(from: codeText.startIndex, to: range.lowerBound),
        "localizedDescription")
      searchFrom = range.upperBound
    }

    // The log calls
    for match in codeText.matches(of: Self.logCall) {
      result.logCalls += 1
      let open = codeText.utf8.distance(from: codeText.startIndex, to: match.range.upperBound)
      guard let close = closingParenthesis(in: masker.code, after: open) else { continue }
      let arguments = plain[open..<close]
      if hasErrorLabel(in: masker.code[open..<close]) {
        add(.errorArgument, at: open, String(decoding: arguments, as: UTF8.self))
      }
      for found in interpolations(in: arguments, base: open)
      where found.expression.contains("throwableMessage(") {
        add(.thrownMessage, at: found.offset, found.expression)
      }
      // What the arguments say outside a string: `log.error("Failed: " + failure.message)`,
      // `log.error(throwableMessage(error) ?? "x")`. The strings are blank in this copy, so the
      // interpolations above are not read twice.
      let argumentCode = String(decoding: masker.code[open..<close], as: UTF8.self)
      for read in errorTextReads(in: argumentCode) {
        add(read.rule, at: open + read.offset, read.text)
      }
    }

    for match in codeText.matches(of: Self.diagCall) {
      let open = codeText.utf8.distance(from: codeText.startIndex, to: match.range.upperBound)
      guard let close = closingParenthesis(in: masker.code, after: open) else { continue }
      if plain[open..<close].contains(0x22) {
        add(.diagText, at: open, String(decoding: plain[open..<close], as: UTF8.self))
      }
    }
    return result
  }

  // MARK: Reading an interpolation

  /// The words that name an error in a closure, a catch or a result: what a string must not
  /// interpolate as it is.
  private static let errorWords = "error|err|e|cause|exception|thrown|underlying|failure"

  // The regexes are compiled once; they are never mutated.

  /// An error, or a property of it that holds text, as a whole interpolation: `error`,
  /// `self.failure`, `error?.message`.
  nonisolated(unsafe) private static let bareError =
    #/^(?:[A-Za-z_]\w*[?!]?\.)*(?:error|err|e|cause|exception|thrown|underlying|failure|navia)[?!]?(?:(?:\.(?:description|debugDescription|message|localizedDescription|localizedFailureReason|errorDescription|failureReason))|\s+as[?!]?\s+NSError)?$/#

  /// A text property of anything named for an error, whatever else its name says: `appError.message`,
  /// `result.failure?.message`, `navia.errorDescription`, in a string or in code.
  nonisolated(unsafe) private static let errorProperty =
    #/\b(?:\w*(?:[Ee]rror|[Ff]ailure|[Ee]xception|[Cc]ause|[Tt]hrown|[Uu]nderlying)|err|e|navia)[?!]?\.(?:description|debugDescription|message|localizedDescription|localizedFailureReason|errorDescription|failureReason)\b/#
    .wordBoundaryKind(.simple)

  /// The calls that read an error's own message.
  nonisolated(unsafe) private static let messageReader =
    #/\b(throwableMessage|naviaMessage|failureMessage)\s*\(/#.wordBoundaryKind(.simple)

  /// What `privacy: .public` may write.
  nonisolated(unsafe) private static let safeForPublic =
    #/^(?:errorTypeName\(.*\)|(?:String\(describing:\s*)?(?:Swift\.)?type\(of:.*\)\)?|.*\.count|.*\.rawValue|.*\.caseName|"[^"\\]*")$/#

  /// A call of a log: `log.warning(`, `Self.log.error(`, `inboundLog.debug(`,
  /// `NyxLog(.app).security(`.
  nonisolated(unsafe) private static let logCall =
    #/(?:[A-Za-z_]*[lL]og(?:ger)?|NyxLog\([^()]*\))\.(?:verbose|debug|info|notice|warning|error|fault|critical|trace|security)\s*\(/#

  /// A call that logs a diagnostic event: `Diag.event(`.
  nonisolated(unsafe) private static let diagCall = #/\bDiag\.event\s*\(/#.wordBoundaryKind(.simple)

  /// An interpolation that is the error itself, or one of its text properties: `error`,
  /// `self.failure`, `error?.message`, `appError.message`, `error as NSError`. A fallback after it
  /// (`error?.message ?? "null"`) and parentheses around it do not hide it.
  private static func isBareError(_ value: String) -> Bool {
    let read = withoutFallback(value)
    return read.wholeMatch(of: Self.bareError) != nil
      || read.wholeMatch(of: Self.errorPropertyWhole) != nil
  }

  /// `errorProperty`, as the whole of a value.
  nonisolated(unsafe) private static let errorPropertyWhole =
    #/^(?:[A-Za-z_]\w*[?!]?\.)*(?:\w*(?:[Ee]rror|[Ff]ailure|[Ee]xception|[Cc]ause|[Tt]hrown|[Uu]nderlying))[?!]?\.(?:description|debugDescription|message|localizedDescription|localizedFailureReason|errorDescription|failureReason)$/#

  /// `value` without its parentheses and without what follows a `??` at its top level.
  private static func withoutFallback(_ value: String) -> String {
    var text = unwrapped(value.trimmingCharacters(in: .whitespacesAndNewlines))
    var depth = 0
    var cut: String.Index?
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      if "([{".contains(character) { depth += 1 }
      if ")]}".contains(character) { depth -= 1 }
      let next = text.index(after: index)
      if depth == 0, character == "?", next < text.endIndex, text[next] == "?" {
        cut = index
        break
      }
      index = next
    }
    if let cut { text = String(text[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines) }
    return unwrapped(text)
  }

  /// `text` without the parentheses that wrap the whole of it.
  private static func unwrapped(_ text: String) -> String {
    var text = text
    while text.hasPrefix("("), text.hasSuffix(")") {
      var depth = 0
      var closesAtEnd = true
      for (offset, character) in text.enumerated() {
        if character == "(" { depth += 1 }
        if character == ")" { depth -= 1 }
        if depth == 0, offset < text.count - 1 {
          closesAtEnd = false
          break
        }
      }
      guard closesAtEnd else { break }
      text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return text
  }

  /// Whether the value calls `failureMessage(of:)` or `naviaMessage(of:)`: Navia's own text.
  private static func readsNaviaMessage(_ value: String) -> Bool {
    value.matches(of: Self.messageReader).contains { $0.output.1 != "throwableMessage" }
  }

  /// What the code of a log call's arguments reads of an error's text, with the offset in `code`:
  /// a message reader, a text property of an error, or a reflection of one.
  private static func errorTextReads(in code: String) -> [(
    rule: Finding.Rule, offset: Int, text: String
  )] {
    var reads: [(Finding.Rule, Int, String)] = []
    func offset(_ index: String.Index) -> Int {
      code.utf8.distance(from: code.startIndex, to: index)
    }
    for match in code.matches(of: Self.messageReader) {
      let name = String(match.output.1)
      reads.append(
        (
          name == "throwableMessage" ? .thrownMessage : .naviaMessage,
          offset(match.range.lowerBound), name
        ))
    }
    for match in code.matches(of: Self.errorProperty) {
      reads.append((.bareError, offset(match.range.lowerBound), String(code[match.range])))
    }
    for index in reflections(in: code) {
      reads.append((.reflectedError, offset(index), "String(describing:)"))
    }
    return reads
  }

  /// `String(describing: error)` or `String(reflecting: error)`: the error's value, written out.
  private static func reflectsError(_ value: String) -> Bool {
    !reflections(in: value).isEmpty
  }

  /// The places in `value` of a `String(describing:)` or `String(reflecting:)` of an error, by the
  /// words an error goes by in its argument; a type's name is no error.
  private static func reflections(in value: String) -> [String.Index] {
    let words = Set(errorWords.split(separator: "|").map(String.init))
    return value.matches(of: #/String\((?:describing|reflecting):\s*/#).compactMap { match in
      let rest = value[match.range.upperBound...]
      var depth = 1
      var end = rest.endIndex
      for index in rest.indices {
        if rest[index] == "(" { depth += 1 }
        if rest[index] == ")" { depth -= 1 }
        if depth == 0 {
          end = index
          break
        }
      }
      let argument = rest[..<end]
      let names = argument.split { !($0.isLetter || $0.isNumber || $0 == "_") }
      let isTypeName = argument.hasPrefix("type(of:") || argument.hasPrefix("Swift.type(of:")
      return !isTypeName && names.contains { words.contains(String($0)) }
        ? match.range.lowerBound : nil
    }
  }

  /// What `privacy: .public` may write: the name of a type, a count, an enum's raw value or case
  /// name, or fixed text.
  private static func isSafeForPublic(_ value: String) -> Bool {
    value.wholeMatch(of: Self.safeForPublic) != nil
  }

  /// An interpolation's value and its privacy argument: `("did", ".public")`.
  private static func split(_ expression: String) -> (value: String, privacy: String?) {
    guard let range = expression.range(of: #",\s*privacy:\s*"#, options: .regularExpression) else {
      return (expression.trimmingCharacters(in: .whitespacesAndNewlines), nil)
    }
    return (
      String(expression[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines),
      String(expression[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  /// Every `\(…)` of `bytes`, nested ones too, with the offset it starts at.
  private static func interpolations(in bytes: ArraySlice<UInt8>, base: Int) -> [(
    expression: String, offset: Int
  )] {
    var found: [(String, Int)] = []
    let array = Array(bytes)
    var index = 0
    while index < array.count {
      guard array[index] == 0x5C else {
        index += 1
        continue
      }
      var next = index + 1
      while next < array.count, array[next] == 0x23 { next += 1 }
      guard next < array.count, array[next] == 0x28 else {
        index += 1
        continue
      }
      var inner = SwiftMasker(Array(array[(next + 1)..<min(array.count, next + 4_001)]))
      inner.consumeInterpolation()
      let length = max(inner.consumed - 1, 0)
      found.append(
        (String(decoding: array[(next + 1)..<(next + 1 + length)], as: UTF8.self), base + index))
      index = next + 1
    }
    return found
  }

  /// The offset of the parenthesis that closes the one before `start`, in code whose strings are blank.
  private static func closingParenthesis(in code: [UInt8], after start: Int) -> Int? {
    var depth = 1
    var index = start
    while index < code.count {
      if code[index] == 0x28 { depth += 1 }
      if code[index] == 0x29 {
        depth -= 1
        if depth == 0 { return index }
      }
      index += 1
    }
    return nil
  }

  /// Whether the call's own arguments, those not inside a bracket, include one labelled `error:`.
  private static func hasErrorLabel(in code: ArraySlice<UInt8>) -> Bool {
    var topLevel: [UInt8] = []
    var depth = 0
    for byte in code {
      if byte == 0x28 || byte == 0x5B || byte == 0x7B { depth += 1 }
      topLevel.append(depth == 0 ? byte : 0x20)
      if byte == 0x29 || byte == 0x5D || byte == 0x7D { depth -= 1 }
    }
    let text = String(decoding: topLevel, as: UTF8.self)
    var from = text.startIndex
    while let range = text.range(of: "error", range: from..<text.endIndex) {
      let before =
        range.lowerBound == text.startIndex ? " " : text[text.index(before: range.lowerBound)]
      let rest = text[range.upperBound...].drop { $0 == " " || $0 == "\n" }
      if !(before.isLetter || before.isNumber || before == "_" || before == "."), rest.first == ":"
      {
        return true
      }
      from = range.upperBound
    }
    return false
  }
}

/// Blanks the comments of a Swift source, and in a second copy its strings as well, keeping every
/// byte offset and every line break.
struct SwiftMasker {
  private let source: [UInt8]
  private var index = 0
  /// The source with its comments blank.
  private(set) var plain: [UInt8] = []
  /// The source with its comments and its strings blank.
  private(set) var code: [UInt8] = []

  init(_ source: [UInt8]) {
    self.source = source
    plain.reserveCapacity(source.count)
    code.reserveCapacity(source.count)
  }

  /// How many bytes `consumeInterpolation()` read.
  var consumed: Int { index }

  mutating func run() {
    lexCode(untilClosingParenthesis: false, inString: false)
  }

  /// Reads up to and including the parenthesis that closes an interpolation that was opened just
  /// before the start of the source.
  mutating func consumeInterpolation() {
    lexCode(untilClosingParenthesis: true, inString: true)
  }

  private static let quote = UInt8(ascii: "\"")
  private static let hash = UInt8(ascii: "#")
  private static let slash = UInt8(ascii: "/")
  private static let star = UInt8(ascii: "*")
  private static let backslash = UInt8(ascii: "\\")
  private static let open = UInt8(ascii: "(")
  private static let close = UInt8(ascii: ")")
  private static let newline = UInt8(ascii: "\n")

  private func peek(_ offset: Int = 0) -> UInt8 {
    index + offset < source.count ? source[index + offset] : 0
  }

  private func blank(_ byte: UInt8) -> UInt8 { byte == Self.newline ? byte : UInt8(ascii: " ") }

  private mutating func keep(_ byte: UInt8, inString: Bool) {
    plain.append(byte)
    code.append(inString ? blank(byte) : byte)
  }

  private mutating func drop(_ byte: UInt8) {
    plain.append(blank(byte))
    code.append(blank(byte))
  }

  private mutating func lexCode(untilClosingParenthesis: Bool, inString: Bool) {
    var depth = 0
    while index < source.count {
      let byte = source[index]
      if byte == Self.slash, peek(1) == Self.slash {
        while index < source.count, source[index] != Self.newline {
          drop(source[index])
          index += 1
        }
        continue
      }
      if byte == Self.slash, peek(1) == Self.star {
        var nesting = 0
        repeat {
          if peek() == Self.slash, peek(1) == Self.star {
            nesting += 1
            drop(source[index])
            drop(source[index + 1])
            index += 2
          } else if peek() == Self.star, peek(1) == Self.slash {
            nesting -= 1
            drop(source[index])
            drop(source[index + 1])
            index += 2
          } else {
            drop(source[index])
            index += 1
          }
        } while nesting > 0 && index < source.count
        continue
      }
      if byte == Self.quote || (byte == Self.hash && startsRawString()) {
        lexString()
        continue
      }
      if byte == Self.open {
        depth += 1
      } else if byte == Self.close {
        if depth == 0 && untilClosingParenthesis {
          keep(byte, inString: inString)
          index += 1
          return
        }
        depth -= 1
      }
      keep(byte, inString: inString)
      index += 1
    }
  }

  /// Whether the `#`s at the index lead into a quote.
  private func startsRawString() -> Bool {
    var offset = 0
    while peek(offset) == Self.hash { offset += 1 }
    return peek(offset) == Self.quote
  }

  private mutating func lexString() {
    var hashes = 0
    while peek() == Self.hash {
      hashes += 1
      keep(Self.hash, inString: true)
      index += 1
    }
    keep(Self.quote, inString: true)
    index += 1
    var multiline = false
    if peek() == Self.quote, peek(1) == Self.quote {
      multiline = true
      keep(Self.quote, inString: true)
      keep(Self.quote, inString: true)
      index += 2
    }
    let closing = multiline ? 3 : 1
    while index < source.count {
      let byte = source[index]
      if byte == Self.backslash, hashesFollow(hashes, after: 1) {
        let next = index + 1 + hashes
        keepRange(index..<min(next, source.count))
        index = next
        if peek() == Self.open {
          keep(Self.open, inString: true)
          index += 1
          lexCode(untilClosingParenthesis: true, inString: true)
        } else if index < source.count {
          keep(source[index], inString: true)
          index += 1
        }
        continue
      }
      if byte == Self.quote, quotes(closing), hashesFollow(hashes, after: closing) {
        keepRange(index..<(index + closing + hashes))
        index += closing + hashes
        return
      }
      keep(byte, inString: true)
      index += 1
    }
  }

  private mutating func keepRange(_ range: Range<Int>) {
    for position in range where position < source.count { keep(source[position], inString: true) }
  }

  private func quotes(_ count: Int) -> Bool {
    (0..<count).allSatisfy { peek($0) == Self.quote }
  }

  private func hashesFollow(_ count: Int, after offset: Int) -> Bool {
    (0..<count).allSatisfy { peek(offset + $0) == Self.hash }
  }
}
