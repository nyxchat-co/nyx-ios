import Foundation

/// An http or https URL as the link preview client reads it: the part of OkHttp's `HttpUrl` that
/// `LinkUrlPolicy` and the redirects need. The text is parsed once, here, into its parts, so the
/// policy, the connection and the request all act on the same host, port and target.
///
/// Stricter than `HttpUrl` where a different reading would be a risk, never looser:
/// - the scheme is followed by exactly `//`;
/// - a host holds only letters, digits, hyphens, dots and underscores once an internationalised
///   name is turned into its ASCII form, or is a bracketed IPv6 literal (which the policy refuses);
/// - a host with a `%` is refused, and so is a port that is empty, zero or over 65 535.
///
/// A backslash is read as a slash, as `HttpUrl` reads it, and the fragment is dropped.
struct LinkURL: Sendable, Hashable {
  /// `http` or `https`, in lower case.
  let scheme: String
  let username: String
  let password: String
  /// The host in lower case, an internationalised name in its `xn--` form; an IPv6 literal without
  /// its brackets, which holds a colon.
  let host: String
  let port: Int
  /// The path as sent, percent-encoded, beginning with `/`.
  let path: String
  /// The query as sent, percent-encoded, without the `?`.
  let query: String?

  /// The target of a request to this URL: the path and the query.
  var requestTarget: String { query.map { path + "?" + $0 } ?? path }

  /// The URL `text` writes, or nil when it is not an http or https URL this client reads.
  init?(_ text: String) {
    let units = Array(text.utf8).drop { $0 <= 0x20 }.reversed().drop { $0 <= 0x20 }.reversed()
    let input = Array(units)
    guard let schemeEnd = input.firstIndex(of: UInt8(ascii: ":")) else { return nil }
    let scheme = String(decoding: input[..<schemeEnd], as: UTF8.self).lowercased()
    guard scheme == "http" || scheme == "https" else { return nil }
    var rest = input[(schemeEnd + 1)...]
    guard rest.starts(with: [UInt8(ascii: "/"), UInt8(ascii: "/")]) else { return nil }
    rest = rest.dropFirst(2)
    self.init(scheme: scheme, afterSlashes: rest)
  }

  private init?(scheme: String, afterSlashes rest: ArraySlice<UInt8>) {
    let delimiters = Set<UInt8>([0x2F, 0x5C, 0x3F, 0x23])  // / \ ? #
    let authorityEnd = rest.firstIndex(where: delimiters.contains) ?? rest.endIndex
    let authority = rest[..<authorityEnd]
    var hostPort = authority[...]
    var username = ""
    var password = ""
    if let at = authority.lastIndex(of: UInt8(ascii: "@")) {
      let userInfo = authority[..<at]
      if let colon = userInfo.firstIndex(of: UInt8(ascii: ":")) {
        username = String(decoding: userInfo[..<colon], as: UTF8.self)
        password = String(decoding: userInfo[(colon + 1)...], as: UTF8.self)
      } else {
        username = String(decoding: userInfo, as: UTF8.self)
      }
      hostPort = authority[(at + 1)...]
    }

    let hostBytes: ArraySlice<UInt8>
    var portBytes: ArraySlice<UInt8>?
    if hostPort.first == UInt8(ascii: "[") {
      guard let close = hostPort.firstIndex(of: UInt8(ascii: "]")) else { return nil }
      hostBytes = hostPort[(hostPort.startIndex + 1)..<close]
      let after = hostPort[(close + 1)...]
      if !after.isEmpty {
        guard after.first == UInt8(ascii: ":") else { return nil }
        portBytes = after.dropFirst()
      }
    } else if let colon = hostPort.lastIndex(of: UInt8(ascii: ":")) {
      hostBytes = hostPort[..<colon]
      portBytes = hostPort[(colon + 1)...]
    } else {
      hostBytes = hostPort
    }

    let isLiteral = hostPort.first == UInt8(ascii: "[")
    guard let host = Self.canonicalHost(hostBytes, isIPv6Literal: isLiteral) else { return nil }
    var port = scheme == "https" ? 443 : 80
    if let portBytes {
      guard !portBytes.isEmpty, portBytes.count <= 5,
        portBytes.allSatisfy({ (0x30...0x39).contains($0) }),
        let parsed = Int(String(decoding: portBytes, as: UTF8.self)), (1...65_535).contains(parsed)
      else { return nil }
      port = parsed
    }

    var tail = rest[authorityEnd...]
    if let hash = tail.firstIndex(of: UInt8(ascii: "#")) { tail = tail[..<hash] }
    var pathBytes = tail
    var queryBytes: ArraySlice<UInt8>?
    if let mark = tail.firstIndex(of: UInt8(ascii: "?")) {
      pathBytes = tail[..<mark]
      queryBytes = tail[(mark + 1)...]
    }
    self.scheme = scheme
    self.username = username
    self.password = password
    self.host = host
    self.port = port
    self.path = Self.encodedPath(pathBytes)
    self.query = queryBytes.map { Self.encode($0, extra: Self.queryExtra) }
  }

  private init(
    scheme: String, username: String, password: String, host: String, port: Int, path: String,
    query: String?
  ) {
    self.scheme = scheme
    self.username = username
    self.password = password
    self.host = host
    self.port = port
    self.path = path
    self.query = query
  }

  /// The URL a `Location` header or a link `reference` names, read against this one, or nil when
  /// it names no http or https URL.
  func resolve(_ reference: String) -> LinkURL? {
    let text = String(
      decoding: Array(reference.utf8).drop { $0 <= 0x20 }.reversed().drop { $0 <= 0x20 }.reversed(),
      as: UTF8.self)
    let bytes = Array(text.utf8)
    if Self.startsWithScheme(bytes) { return LinkURL(text) }
    if bytes.starts(with: [0x2F, 0x2F]) || bytes.starts(with: [0x5C, 0x5C])
      || bytes.starts(with: [0x2F, 0x5C]) || bytes.starts(with: [0x5C, 0x2F])
    {
      return LinkURL(scheme: scheme, afterSlashes: bytes[2...])
    }
    var tail = bytes[...]
    if let hash = tail.firstIndex(of: UInt8(ascii: "#")) { tail = tail[..<hash] }
    var referencePath = tail
    var referenceQuery: ArraySlice<UInt8>?
    if let mark = tail.firstIndex(of: UInt8(ascii: "?")) {
      referencePath = tail[..<mark]
      referenceQuery = tail[(mark + 1)...]
    }
    let newPath: String
    let newQuery: String?
    if referencePath.isEmpty {
      newPath = path
      newQuery = referenceQuery.map { Self.encode($0, extra: Self.queryExtra) } ?? query
    } else {
      let first = referencePath.first
      let merged: String
      if first == UInt8(ascii: "/") || first == UInt8(ascii: "\\") {
        merged = Self.encodedPath(referencePath)
      } else {
        let directory = path.prefix(through: path.lastIndex(of: "/") ?? path.startIndex)
        merged = String(directory) + Self.encodedSegments(referencePath)
      }
      newPath = Self.removeDotSegments(merged)
      newQuery = referenceQuery.map { Self.encode($0, extra: Self.queryExtra) }
    }
    return LinkURL(
      scheme: scheme, username: username, password: password, host: host, port: port,
      path: newPath, query: newQuery)
  }

  // MARK: Parts

  private static func startsWithScheme(_ bytes: [UInt8]) -> Bool {
    guard let first = bytes.first, isLetter(first) else { return false }
    for byte in bytes.dropFirst() {
      if byte == UInt8(ascii: ":") { return true }
      let allowed =
        isLetter(byte) || (0x30...0x39).contains(byte) || [0x2B, 0x2D, 0x2E].contains(byte)
      if !allowed { return false }
    }
    return false
  }

  private static func isLetter(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
  }

  /// The host in its canonical form, or nil when it is empty or holds anything a name does not.
  private static func canonicalHost(_ bytes: ArraySlice<UInt8>, isIPv6Literal: Bool) -> String? {
    guard !bytes.isEmpty, !bytes.contains(UInt8(ascii: "%")) else { return nil }
    if isIPv6Literal {
      // Only ever refused by the policy: any other reading of the bytes would be a guess
      let allowed = bytes.allSatisfy { byte in
        (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
          || byte == UInt8(ascii: ":") || byte == UInt8(ascii: ".")
      }
      guard allowed, bytes.contains(UInt8(ascii: ":")) else { return nil }
      return String(decoding: bytes, as: UTF8.self).lowercased()
    }
    var ascii = Array(bytes)
    if ascii.contains(where: { $0 >= 0x80 }) {
      let text = String(decoding: bytes, as: UTF8.self)
      guard let converted = URLComponents(string: "https://" + text)?.encodedHost,
        converted.utf8.allSatisfy({ $0 < 0x80 })
      else { return nil }
      ascii = Array(converted.utf8)
    }
    let lowered = ascii.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
    let allowed = lowered.allSatisfy { byte in
      (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == UInt8(ascii: "-")
        || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_")
    }
    guard allowed else { return nil }
    return String(decoding: lowered, as: UTF8.self)
  }

  private static let pathExtra: Set<UInt8> = Set(Array("\"<>^`{}|".utf8))
  private static let queryExtra: Set<UInt8> = Set(Array("\"'<>".utf8))

  /// The path of `bytes` percent-encoded, with each backslash a slash, beginning with `/` and
  /// without its dot segments.
  private static func encodedPath(_ bytes: ArraySlice<UInt8>) -> String {
    let encoded = encodedSegments(bytes)
    return removeDotSegments(encoded.hasPrefix("/") ? encoded : "/" + encoded)
  }

  /// `bytes` percent-encoded as a path, with each backslash a slash, as written: a relative path
  /// stays relative, and its dot segments stay for the caller to remove once it is joined.
  private static func encodedSegments(_ bytes: ArraySlice<UInt8>) -> String {
    let slashed = bytes.map { $0 == UInt8(ascii: "\\") ? UInt8(ascii: "/") : $0 }
    return encode(slashed[...], extra: pathExtra)
  }

  /// `bytes` with every control character, space, non-ASCII byte, byte of `extra` and `%` that does
  /// not start an escape written as `%` and two hex digits.
  private static func encode(_ bytes: ArraySlice<UInt8>, extra: Set<UInt8>) -> String {
    var out = [UInt8]()
    let array = Array(bytes)
    for (index, byte) in array.enumerated() {
      let isEscape =
        byte == UInt8(ascii: "%") && index + 2 < array.count
        && isHex(array[index + 1]) && isHex(array[index + 2])
      if byte == UInt8(ascii: "%") && !isEscape {
        out.append(contentsOf: Array("%25".utf8))
      } else if byte <= 0x20 || byte >= 0x7F || extra.contains(byte) {
        out.append(contentsOf: Array(String(format: "%%%02X", UInt32(byte)).utf8))
      } else {
        out.append(byte)
      }
    }
    return String(decoding: out, as: UTF8.self)
  }

  private static func isHex(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
  }

  /// `path` without its `.` and `..` segments (RFC 3986 §5.2.4); a path that climbs past the root
  /// stays at it.
  private static func removeDotSegments(_ path: String) -> String {
    var segments: [Substring] = []
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    for (index, part) in parts.enumerated() {
      if part == "." || part.lowercased() == "%2e" {
        if index == parts.count - 1 { segments.append("") }
      } else if part == ".." || ["%2e.", ".%2e", "%2e%2e"].contains(part.lowercased()) {
        if segments.count > 1 { segments.removeLast() }
        if index == parts.count - 1 { segments.append("") }
      } else {
        segments.append(part)
      }
    }
    let joined = segments.joined(separator: "/")
    return joined.hasPrefix("/") ? joined : "/" + joined
  }
}

/// Where a link preview may be fetched from (`docs/protocols/whistles.md`, "Messages, receipts and
/// the ratchet"): an https URL on port 443, with no user info and a host name, never an address. A
/// host whose last label does not start with a letter (`127.0.0.1`, `2130706433`, `0x7f.1`,
/// `[::1]`) is an address in some spelling, and one with no dot is a name only a local network
/// knows; both are refused here, and `GuardedDns` checks what any other name resolves to.
/// Nyx-android's `LinkUrlPolicy`.
struct LinkUrlPolicy: Sendable {
  static let httpsPort = 443

  /// The only port allowed; 443 outside tests.
  let port: Int
  /// Whether `localhost` is a host; false outside tests.
  let allowSingleLabelHost: Bool

  init(port: Int = LinkUrlPolicy.httpsPort, allowSingleLabelHost: Bool = false) {
    self.port = port
    self.allowSingleLabelHost = allowSingleLabelHost
  }

  func allows(_ url: LinkURL) -> Bool {
    if url.scheme != "https" || url.port != port { return false }
    if !url.username.isEmpty || !url.password.isEmpty { return false }
    let host = Array(url.host.utf8)
    if host.isEmpty || host.contains(UInt8(ascii: ":")) { return false }
    guard let lastDot = host.lastIndex(of: UInt8(ascii: ".")) else {
      return allowSingleLabelHost && Self.isASCIILetter(host[0])
    }
    let tld = host[(lastDot + 1)...]
    guard let first = tld.first else { return false }
    return Self.isASCIILetter(first)
  }

  private static func isASCIILetter(_ byte: UInt8) -> Bool {
    (0x61...0x7A).contains(byte) || (0x41...0x5A).contains(byte)
  }
}
