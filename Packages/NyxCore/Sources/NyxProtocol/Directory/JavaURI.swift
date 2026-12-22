/// The components `java.net.URI(text)` reads, as Android's libcore parses a URI
/// (`java/net/URI.java`, its `Parser`, rule for rule): RFC 2396 with RFC 2732's IPv6 literals, the
/// JDK's deviations (an empty authority before a path, a query or a fragment; an empty path), and
/// Android's own changes, an underscore in a host name and `_` and `.` in an IPv6 scope id.
/// `MediatorOrigin` reads the WebSocket URL with it, so a URL resolves to the origin Android
/// resolves it to, and fails where Android's throws; `BlobUrlPolicy` reads a blob grant's URL with
/// it, as nyx-android's does.
///
/// Every component is checked as the JDK checks it (scheme, authority, path, query, fragment); the
/// scheme, the host and the port are kept, and the raw authority, path, query and fragment, each as
/// written. An authority that does not parse as a server but is a registry name (`a!b`,
/// `h:99999999999`) leaves the host nil and the port -1, as on Android. It works on UTF-16 code
/// units, as Java does on `char`s.
public struct JavaURI: Sendable, Hashable {
  /// `getScheme()`, as written.
  public private(set) var scheme: String?

  /// `getHost()`: a host name or an IPv4 address as written, or an IPv6 literal with its brackets.
  public private(set) var host: String?

  /// `getPort()`: -1 when the URI names none.
  public private(set) var port: Int32 = -1

  /// `getRawAuthority()`: the authority as written, a user info and a port included; nil for no
  /// authority or an empty one (`https:///path`).
  public private(set) var rawAuthority: String?

  /// `getRawPath()`: the path as written, empty when there is none; nil for an opaque URI
  /// (`mailto:a@b`).
  public private(set) var rawPath: String?

  /// `getRawQuery()`: the query as written, without its `?`; nil without a `?`.
  public private(set) var rawQuery: String?

  /// `getRawFragment()`: the fragment as written, without its `#`; nil without a `#`.
  public private(set) var rawFragment: String?

  /// What `URI(text)` throws: a `URISyntaxException`, or the `NumberFormatException` the parser
  /// lets through for an IPv4 part of an IPv6 literal whose number overflows an `int`.
  public enum Failure: Error, Equatable, Sendable {
    case syntax(String)
    case numberFormat
  }

  public init(_ text: String) throws(Failure) {
    var parser = URIParser(input: Array(text.utf16))
    try parser.parse()
    scheme = parser.scheme
    host = parser.host
    port = parser.port
    rawAuthority = parser.authority
    rawPath = parser.path
    rawQuery = parser.query
    rawFragment = parser.fragment
  }
}

/// A pair of masks over US-ASCII, as `URI`'s `lowMask` and `highMask` pairs: bit `c` of `low` for a
/// character below 64, bit `c - 64` of `high` for one below 128. Bit 0 of `low`, `escaped`, stands
/// for an escape pair or a visible non-ASCII character.
private struct URICharClass {
  var low: UInt64
  var high: UInt64

  static func | (lhs: URICharClass, rhs: URICharClass) -> URICharClass {
    URICharClass(low: lhs.low | rhs.low, high: lhs.high | rhs.high)
  }

  /// `lowMask(chars)` and `highMask(chars)`.
  static func of(_ chars: String) -> URICharClass {
    var mask = URICharClass(low: 0, high: 0)
    for unit in chars.utf16 {
      if unit < 64 { mask.low |= 1 << UInt64(unit) }
      if unit >= 64 && unit < 128 { mask.high |= 1 << UInt64(unit - 64) }
    }
    return mask
  }

  /// `lowMask(first, last)`, the bits of `first...last` clamped to 0...63.
  static func lowRange(_ first: UInt16, _ last: UInt16) -> UInt64 {
    let from = max(min(Int(first), 63), 0)
    let to = max(min(Int(last), 63), 0)
    guard from <= to else { return 0 }
    return (from...to).reduce(0) { $0 | 1 << UInt64($1) }
  }

  /// `highMask(first, last)`, the bits of `first...last` clamped to 64...127.
  static func highRange(_ first: UInt16, _ last: UInt16) -> UInt64 {
    let from = max(min(Int(first), 127), 64) - 64
    let to = max(min(Int(last), 127), 64) - 64
    guard from <= to else { return 0 }
    return (from...to).reduce(0) { $0 | 1 << UInt64($1) }
  }

  /// `match(c, lowMask, highMask)`: U+0000 never matches.
  func matches(_ unit: UInt16) -> Bool {
    if unit == 0 { return false }
    if unit < 64 { return low & (1 << UInt64(unit)) != 0 }
    if unit < 128 { return high & (1 << UInt64(unit - 64)) != 0 }
    return false
  }

  var allowsEscapes: Bool { low & URICharClass.escaped.low != 0 }

  // The character classes, as `URI` declares them.
  static let digit = URICharClass(low: lowRange(0x30, 0x39), high: 0)  // 0-9
  static let upAlpha = URICharClass(low: 0, high: highRange(0x41, 0x5A))  // A-Z
  static let lowAlpha = URICharClass(low: 0, high: highRange(0x61, 0x7A))  // a-z
  static let alpha = lowAlpha | upAlpha
  static let alphanum = digit | alpha
  static let hex =
    digit | URICharClass(low: 0, high: highRange(0x41, 0x46) | highRange(0x61, 0x66))  // A-F a-f
  static let mark = of("-_.!~*'()")
  static let unreserved = alphanum | mark
  static let reserved = of(";/?:@&=+$,[]")
  static let escaped = URICharClass(low: 1, high: 0)
  static let uric = reserved | unreserved | escaped
  static let pchar = unreserved | escaped | of(":@&=+$,")
  static let path = pchar | of(";/")
  static let dash = of("-")
  static let underscore = of("_")
  static let dot = of(".")
  static let userInfo = unreserved | escaped | of(";:&=+$,")
  static let regName = unreserved | escaped | of("$,;:@&=+")
  static let server = userInfo | alphanum | dash | of(".:@[]")
  static let serverPercent = server | of("%")
  static let scheme = alpha | digit | of("+-.")
  static let scopeID = alphanum | of("_.")
}

/// `URI.Parser`, with `requireServerAuthority` false, as `URI(String)` runs it.
private struct URIParser {
  let input: [UInt16]
  var scheme: String?
  var host: String?
  var port: Int32 = -1
  var authority: String?
  var path: String?
  var query: String?
  var fragment: String?
  var ipv6ByteCount = 0

  init(input: [UInt16]) {
    self.input = input
  }

  private func fail(_ reason: String) -> JavaURI.Failure {
    .syntax(reason)
  }

  private func text(_ start: Int, _ end: Int) -> String {
    String(decoding: input[start..<end], as: UTF16.self)
  }

  // MARK: - Scanning

  private func at(_ start: Int, _ end: Int, _ unit: UInt16) -> Bool {
    start < end && input[start] == unit
  }

  private func at(_ start: Int, _ end: Int, _ word: String) -> Bool {
    let units = Array(word.utf16)
    guard units.count <= end - start else { return false }
    return input[start..<(start + units.count)].elementsEqual(units)
  }

  /// The index after `unit` when it stands at `start`, otherwise `start`.
  private func scan(_ start: Int, _ end: Int, _ unit: UInt16) -> Int {
    start < end && input[start] == unit ? start + 1 : start
  }

  /// The index of the first character of `stop`, or -1 at a character of `error` first, or `end`.
  private func scan(_ start: Int, _ end: Int, error: String, stop: String) -> Int {
    var position = start
    while position < end {
      let unit = input[position]
      if error.utf16.contains(unit) { return -1 }
      if stop.utf16.contains(unit) { break }
      position += 1
    }
    return position
  }

  /// `scanEscape`: past an escape pair `%XX`, or past one visible non-ASCII character.
  private func scanEscape(_ start: Int, _ n: Int, _ first: UInt16) throws(JavaURI.Failure) -> Int {
    if first == 0x25 {  // %
      if start + 3 <= n && URICharClass.hex.matches(input[start + 1])
        && URICharClass.hex.matches(input[start + 2])
      {
        return start + 3
      }
      throw fail("Malformed escape pair")
    }
    if first > 128 && !isSpaceChar(first) && !isISOControl(first) { return start + 1 }
    return start
  }

  /// The index after the run of characters `mask` takes, escapes included where it allows them.
  private func scan(_ start: Int, _ n: Int, _ mask: URICharClass) throws(JavaURI.Failure) -> Int {
    var position = start
    while position < n {
      let unit = input[position]
      if mask.matches(unit) {
        position += 1
        continue
      }
      if mask.allowsEscapes {
        let next = try scanEscape(position, n, unit)
        if next > position {
          position = next
          continue
        }
      }
      break
    }
    return position
  }

  private func checkChars(
    _ start: Int, _ end: Int, _ mask: URICharClass, _ what: String
  ) throws(JavaURI.Failure) {
    if try scan(start, end, mask) < end { throw fail("Illegal character in \(what)") }
  }

  private func checkChar(
    _ position: Int, _ mask: URICharClass, _ what: String
  ) throws(JavaURI.Failure) {
    try checkChars(position, position + 1, mask, what)
  }

  /// `Character.isSpaceChar`: a space, line or paragraph separator. A surrogate is none.
  private func isSpaceChar(_ unit: UInt16) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    switch scalar.properties.generalCategory {
    case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
    default: return false
    }
  }

  /// `Character.isISOControl`: U+0000 to U+001F and U+007F to U+009F.
  private func isISOControl(_ unit: UInt16) -> Bool {
    unit <= 0x1F || (0x7F...0x9F).contains(unit)
  }

  /// `Integer.parseInt` of the digits in `start..<end`.
  private func parseInt(_ start: Int, _ end: Int) -> Int32? {
    JavaText.parseInt(input[start..<end], radix: 10)
  }

  // MARK: - Parsing

  /// `[<scheme>:]<scheme-specific-part>[#<fragment>]`
  mutating func parse() throws(JavaURI.Failure) {
    let n = input.count
    var p = scan(0, n, error: "/?#", stop: ":")
    if p >= 0 && at(p, n, 0x3A) {  // :
      if p == 0 { throw fail("Expected scheme name") }
      try checkChar(0, .alpha, "scheme name")
      try checkChars(1, p, .scheme, "scheme name")
      scheme = text(0, p)
      p += 1
      if at(p, n, 0x2F) {  // /
        p = try parseHierarchical(p, n)
      } else {
        let q = scan(p, n, error: "", stop: "#")
        if q <= p { throw fail("Expected scheme-specific part") }
        try checkChars(p, q, .uric, "opaque part")
        p = q
      }
    } else {
      p = try parseHierarchical(0, n)
    }
    if at(p, n, 0x23) {  // #
      try checkChars(p + 1, n, .uric, "fragment")
      fragment = text(p + 1, n)
      p = n
    }
    if p < n { throw fail("end of URI") }
  }

  /// `[//authority]<path>[?<query>]`, with an empty authority allowed before a non-empty path,
  /// query or fragment, and an empty path.
  private mutating func parseHierarchical(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    var p = start
    if at(p, n, 0x2F) && at(p + 1, n, 0x2F) {  // //
      p += 2
      let q = scan(p, n, error: "", stop: "/?#")
      if q > p {
        p = try parseAuthority(p, q)
      } else if q >= n {
        throw fail("Expected authority")
      }
    }
    var q = scan(p, n, error: "", stop: "?#")
    try checkChars(p, q, .path, "path")
    path = text(p, q)
    p = q
    if at(p, n, 0x3F) {  // ?
      p += 1
      q = scan(p, n, error: "", stop: "#")
      try checkChars(p, q, .uric, "query")
      query = text(p, q)
      p = q
    }
    return p
  }

  /// `authority = server | reg_name`: a server when the whole authority parses as one, otherwise a
  /// registry name, which has no host.
  private mutating func parseAuthority(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    let p = start
    var q = p
    var serverFailure: JavaURI.Failure?

    let serverChars: Bool
    if scan(p, n, error: "", stop: "]") > p {
      // An IPv6 literal, where `%` starts a scope id rather than an escape.
      serverChars = try scan(p, n, .serverPercent) == n
    } else {
      serverChars = try scan(p, n, .server) == n
    }
    let regChars = try scan(p, n, .regName) == n

    if regChars && !serverChars {
      // A registry-based authority.
      authority = text(p, n)
      return n
    }

    if serverChars {
      do throws(JavaURI.Failure) {
        q = try parseServer(p, n)
        if q < n { throw fail("Expected end of authority") }
      } catch {
        // Only a `URISyntaxException` is caught on Android.
        if case .numberFormat = error { throw error }
        host = nil
        port = -1
        serverFailure = error
        q = p
      }
    }

    if q < n {
      if regChars {
        // A registry-based authority.
      } else if let serverFailure {
        throw serverFailure
      } else {
        throw fail("Illegal character in authority")
      }
    }
    authority = text(p, n)
    return n
  }

  /// `[<userinfo>@]<host>[:<port>]`
  private mutating func parseServer(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    var p = start
    var q = scan(p, n, error: "/?#", stop: "@")
    if q >= p && at(q, n, 0x40) {  // @
      try checkChars(p, q, .userInfo, "user info")
      p = q + 1
    }

    if at(p, n, 0x5B) {  // [
      p += 1
      q = scan(p, n, error: "/?#", stop: "]")
      guard q > p && at(q, n, 0x5D) else {  // ]
        throw fail("Expected closing bracket for IPv6 address")
      }
      let r = scan(p, q, error: "", stop: "%")
      if r > p {
        _ = try parseIPv6Reference(p, r)
        if r + 1 == q { throw fail("scope id expected") }
        try checkChars(r + 1, q, .scopeID, "scope id")
      } else {
        _ = try parseIPv6Reference(p, q)
      }
      host = text(p - 1, q + 1)
      p = q + 1
    } else {
      q = parseIPv4Address(p, n)
      if q <= p { q = try parseHostname(p, n) }
      p = q
    }

    if at(p, n, 0x3A) {  // :
      p += 1
      q = scan(p, n, error: "", stop: "/")
      if q > p {
        try checkChars(p, q, .digit, "port number")
        guard let value = parseInt(p, q) else { throw fail("Malformed port number") }
        port = value
        p = q
      }
    }
    if p < n { throw fail("Expected port number") }
    return p
  }

  /// A run of decimal digits whose value fits in a byte.
  private func scanByte(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    let q = try scan(start, n, .digit)
    if q <= start { return q }
    guard let value = parseInt(start, q) else { throw .numberFormat }
    return value > 255 ? start : q
  }

  /// An IPv4 address, the whole interval when `strict`; -1 when the interval does not start with
  /// digits and dots, and a failure when those do not make an address.
  private func scanIPv4Address(
    _ start: Int, _ n: Int, strict: Bool
  ) throws(JavaURI.Failure) -> Int {
    var p = start
    var q: Int
    let m = try scan(p, n, .digit | .dot)
    if m <= p || (strict && m != n) { return -1 }
    repeat {
      q = try scanByte(p, m)
      if q <= p { break }
      p = q
      q = scan(p, m, 0x2E)
      if q <= p { break }
      p = q
      q = try scanByte(p, m)
      if q <= p { break }
      p = q
      q = scan(p, m, 0x2E)
      if q <= p { break }
      p = q
      q = try scanByte(p, m)
      if q <= p { break }
      p = q
      q = scan(p, m, 0x2E)
      if q <= p { break }
      p = q
      q = try scanByte(p, m)
      if q <= p { break }
      p = q
      if q < m { break }
      return q
    } while false
    throw fail("Malformed IPv4 address")
  }

  private func takeIPv4Address(
    _ start: Int, _ n: Int, _ expected: String
  ) throws(JavaURI.Failure) -> Int {
    let p = try scanIPv4Address(start, n, strict: true)
    if p <= start { throw fail("Expected \(expected)") }
    return p
  }

  /// An IPv4 address followed by nothing or a `:`, or -1.
  private mutating func parseIPv4Address(_ start: Int, _ n: Int) -> Int {
    var p: Int
    do {
      p = try scanIPv4Address(start, n, strict: false)
    } catch {
      return -1
    }
    if p > start && p < n && input[p] != 0x3A { p = -1 }  // :
    if p > start { host = text(start, p) }
    return p
  }

  /// `hostname = domainlabel [ "." ] | 1*( domainlabel "." ) toplabel [ "." ]`, where a label is
  /// alphanumerics with `-` and, on Android, `_` inside, and the last label of several starts with
  /// a letter.
  private mutating func parseHostname(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    var p = start
    var q: Int
    var l = -1  // the start of the last label
    repeat {
      q = try scan(p, n, .alphanum)
      if q <= p { break }
      l = p
      p = q
      q = try scan(p, n, .alphanum | .dash | .underscore)
      if q > p {
        if input[q - 1] == 0x2D { throw fail("Illegal character in hostname") }  // -
        p = q
      }
      q = scan(p, n, 0x2E)  // .
      if q <= p { break }
      p = q
    } while p < n

    if p < n && !at(p, n, 0x3A) { throw fail("Illegal character in hostname") }
    if l < 0 { throw fail("Expected hostname") }
    if l > start && !URICharClass.alpha.matches(input[l]) {
      throw fail("Illegal character in hostname")
    }
    host = text(start, p)
    return p
  }

  /// An IPv6 address (RFC 2373, with `::` before an IPv4 address), of exactly 16 bytes without
  /// compressed zeros and fewer with them.
  private mutating func parseIPv6Reference(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    var p = start
    var compressedZeros = false
    let q = try scanHexSeq(p, n)
    if q > p {
      p = q
      if at(p, n, "::") {
        compressedZeros = true
        p = try scanHexPost(p + 2, n)
      } else if at(p, n, 0x3A) {
        p = try takeIPv4Address(p + 1, n, "IPv4 address")
        ipv6ByteCount += 4
      }
    } else if at(p, n, "::") {
      compressedZeros = true
      p = try scanHexPost(p + 2, n)
    }
    if p < n { throw fail("Malformed IPv6 address") }
    if ipv6ByteCount > 16 { throw fail("IPv6 address too long") }
    if !compressedZeros && ipv6ByteCount < 16 { throw fail("IPv6 address too short") }
    if compressedZeros && ipv6ByteCount == 16 { throw fail("Malformed IPv6 address") }
    return p
  }

  private mutating func scanHexPost(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    var p = start
    if p == n { return p }
    let q = try scanHexSeq(p, n)
    if q > p {
      p = q
      if at(p, n, 0x3A) {
        p += 1
        p = try takeIPv4Address(p, n, "hex digits or IPv4 address")
        ipv6ByteCount += 4
      }
    } else {
      p = try takeIPv4Address(p, n, "hex digits or IPv4 address")
      ipv6ByteCount += 4
    }
    return p
  }

  /// `hex4 *( ":" hex4 )`, or -1 when none starts here.
  private mutating func scanHexSeq(_ start: Int, _ n: Int) throws(JavaURI.Failure) -> Int {
    var p = start
    var q = try scan(p, n, .hex)
    if q <= p { return -1 }
    if at(q, n, 0x2E) { return -1 }  // the start of an IPv4 address
    if q > p + 4 { throw fail("IPv6 hexadecimal digit sequence too long") }
    ipv6ByteCount += 2
    p = q
    while p < n {
      if !at(p, n, 0x3A) { break }
      if at(p + 1, n, 0x3A) { break }  // ::
      p += 1
      q = try scan(p, n, .hex)
      if q <= p { throw fail("Expected digits for an IPv6 address") }
      if at(q, n, 0x2E) {  // the start of an IPv4 address
        p -= 1
        break
      }
      if q > p + 4 { throw fail("IPv6 hexadecimal digit sequence too long") }
      ipv6ByteCount += 2
      p = q
    }
    return p
  }
}
