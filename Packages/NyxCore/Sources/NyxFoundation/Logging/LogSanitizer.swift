import Foundation

/// The redaction every log line goes through before `NyxLog` writes it: the sanitizer of
/// nyx-android's `Logger`, rule for rule, and one rule more for a byte
/// array written in decimal, a shape only Swift writes.
///
/// Threat model: anyone who can read the device's logs (a trusted computer, a sysdiagnose, a crash
/// report) must not learn DIDComm identifiers, message bodies, nonces or key material, PINs or
/// tokens. Nyx sources talk to journalists and NGOs, so one leaked peer DID can tie two people
/// together even while the messages stay encrypted (OWASP MASVS-STORAGE-2, CWE-532).
///
/// This is defence in depth: call sites still keep secrets out of the text they hand over, since
/// patterns cannot recognise every shape a secret arrives in. `sanitize(_:)` reads at most
/// `maxMessageLength` UTF-16 code units, so the time it takes stays bounded, and its patterns
/// are possessive where a string value is read, so none of them backtracks once per character.
///
/// The patterns run on ICU through `NSRegularExpression`, as `java.util.regex` does on an Android
/// device; their source text is the Android one.
public enum LogSanitizer {
  /// What a redacted value is replaced with.
  static let redacted = "[REDACTED]"

  /// What ends a truncated DID and a message cut at `maxMessageLength`.
  static let ellipsis = "…"

  /// The number of leading characters of a DID kept in logs: enough to tell `did:peer:` from
  /// `did:key:` while dropping the identifying key material that follows.
  public static let didPrefixLength = 12

  /// The shortest run of hex characters treated as key material: 32 hex characters are a 128-bit
  /// nonce, and longer runs (256-bit keys, digests) are covered by the same rule.
  static let minHexSecretLength = 32

  /// The shortest run of base64url characters treated as a secret: 22 characters encode the 16
  /// bytes of a blob id, a relay handle or a session nonce.
  static let minBase64URLSecretLength = 22

  /// The fewest elements of a decimal byte array treated as key material: 8 bytes, so a 12-byte
  /// nonce, a 16-byte tag or blob id and a 32-byte key or digest are all covered, while a short
  /// list of small numbers (`[1, 2, 3]`) stays readable.
  static let minByteArraySecretLength = 8

  /// The longest message `sanitize(_:)` reads, in UTF-16 code units, as Android counts a string's
  /// length. An error's description, which a peer's frame can fill, may run far longer. A longer
  /// message is cut to this many code units before any pattern runs, so their work stays bounded,
  /// and the result ends in an ellipsis.
  public static let maxMessageLength = 4_000

  /// A byte array as Swift writes a `[UInt8]` or an `[Int8]`, its elements in decimal
  /// (`[12, 200, 3, …]`): a key, a nonce or a digest held as bytes, interpolated into a message or
  /// reflected into a description. Kotlin writes a `ByteArray` as `[B@1b6d3586`, so Android has no
  /// rule for it, and none of the rules ported from it matches this shape: the separators break a
  /// hex or base64url run, and a key-value rule takes only the first element. It runs before them,
  /// so `wrappedKey: [12, 200, …]` has lost its bytes by the time the `key` rule reads it.
  ///
  /// An array of `minByteArraySecretLength` elements or more is redacted, and so is one of any
  /// length that the cut at `maxMessageLength` leaves open at the end of the text.
  private static let decimalByteArray: NSRegularExpression = {
    let element = #"-?\d{1,3}+\b"#
    let next = #"\s*+,\s*+"# + element
    let long = "(?:\(next)){\(minByteArraySecretLength - 1),}+" + #"\s*+\]?+"#
    let leftOpen = "(?:\(next))*+" + #"[\s,]*+\z"#
    return regex(#"\[\s*+"# + element + "(?:\(long)|\(leftOpen))")
  }()

  /// Sensitive key-value shapes, redacted whole, in this order.
  private static let sensitivePatterns: [NSRegularExpression] = [
    // Message bodies: everything after a `body:` / `body=` / `"body":` marker is dropped,
    // including any following lines, since DIDComm plaintext lives there.
    regex(#"\bbody\b"?\s*[:=]\s*[\s\S]*"#, caseInsensitive: true),
    // 6-digit PINs.
    regex(#"\b\d{6}\b"#),
    regex(#"pin\s*[:=]\s*\S+"#, caseInsensitive: true),
    regex(#"password\s*[:=]\s*\S+"#, caseInsensitive: true),
    regex(#"token\s*[:=]\s*\S+"#, caseInsensitive: true),
    regex(#"secret\s*[:=]\s*\S+"#, caseInsensitive: true),
    // The (?<!:) guard keeps this off `did:key:…`, which would otherwise be swallowed whole and
    // defeat the DID truncation below. Deliberately not `\bkey`: a word boundary would stop this
    // matching `apiKey:`, `api_key=`, `signingKey:`, `secretKey` and `privateKey`, the shapes real
    // credentials arrive in, and would only spare `monkey: banana`.
    regex(#"(?<!:)key\s*[:=]\s*\S+"#, caseInsensitive: true),
    regex(#"auth\s*[:=]\s*\S+"#, caseInsensitive: true),
    regex(#"seed\s*[:=]\s*\S+"#, caseInsensitive: true),
    // Nonces, salts, raw key material and digests rendered as hex.
    regex(#"\b[0-9a-fA-F]{\#(minHexSecretLength),}\b"#),
  ]

  /// Members of a JSON text that carry a blob capability or a key (`docs/protocols/attachments.md`,
  /// "Mediator control frames and transport", "Logging"): their value, a string with any escapes or
  /// a bare scalar, gives way to `"[REDACTED]"` while the member name stays. The key-value patterns
  /// above miss them, because the closing quote sits between the name and its colon.
  ///
  /// A string value ends at its closing quote, or at the end of the text, where a cut at
  /// `maxMessageLength` can leave it open, a backslash last included. It is read unrolled and
  /// possessive, a run of plain characters and then each escape with the run after it, so the
  /// match never backtracks into the value.
  private static let jsonSecretMember = regex(
    #""(key|token|url|upload_id|blob|digest|nonce|session)"\s*+:\s*+"#
      + #"(?:"[^"\\]*+(?:\\.[^"\\]*+)*+(?:"|\\?\z)|[^,}\]\s"]++)"#,
    caseInsensitive: true
  )

  /// The query of an http(s) URL, where V4 signatures, credentials and upload ids travel.
  private static let urlQuery = regex(#"(https?://[^\s"?#]*)\?[^\s"]*"#, caseInsensitive: true)

  /// An upload id written as a query parameter or a key-value pair.
  private static let uploadID = regex(#"upload_id\s*[:=]\s*\S+"#, caseInsensitive: true)

  /// Base64url runs of 22 characters or more: blob ids and nonces (16 bytes), keys, digests and
  /// tokens (32 bytes), relay handles and UUIDs. A backstop for values that reach a message
  /// outside a JSON member; it also takes other long words, which is the accepted cost.
  private static let base64URLRun = regex(#"[A-Za-z0-9_-]{\#(minBase64URLSecretLength),}"#)

  /// A run `base64URLRun` leaves alone: a type name of letters only that ends in `Exception` or
  /// `Error`, which is what triage reads (`TimeoutCancellationException`, `DecodingError`). A
  /// random base64url value ends that way about once in 64^5.
  private static let typeName = regex(#"\A[A-Za-z]+(?:Exception|Error)\z"#)

  /// Decentralized identifiers. Truncated rather than redacted whole, so that a line still says
  /// which DID method failed without carrying the identifier.
  private static let didPattern = regex(#"did:[a-zA-Z0-9]+:[A-Za-z0-9._%:\-]+"#)

  /// `message` with its sensitive data redacted.
  ///
  /// Redacts, in order:
  /// - byte arrays written in decimal (`[12, 200, 3, …]`) of `minByteArraySecretLength` elements
  ///   or more, or left open by the cut; the one rule Android does not have
  /// - message bodies (everything after a `body:` / `body=` / `"body":` marker)
  /// - 6-digit PINs
  /// - `pin` / `password` / `token` / `secret` / `key` / `auth` / `seed` key-value pairs
  /// - hex runs of 32 characters or more (nonces, salts, raw keys, digests)
  /// - the values of the JSON members `"key"`, `"token"`, `"url"`, `"upload_id"`, `"blob"`,
  ///   `"digest"`, `"nonce"` and `"session"`, whatever their length
  /// - the query of every http(s) URL, and `upload_id` key-value pairs
  /// - decentralized identifiers, truncated to their first `didPrefixLength` characters
  /// - base64url runs of 22 characters or more (blob ids, handles, keys, digests, tokens, UUIDs),
  ///   but for a type name ending in `Exception` or `Error`, last, so a DID keeps the method
  ///   prefix it was truncated to
  ///
  /// A message longer than `maxMessageLength` is cut first, and the result ends in an ellipsis.
  public static func sanitize(_ message: String) -> String {
    let cut = truncated(message)
    var sanitized = replacing(decimalByteArray, in: cut ?? message, withTemplate: redacted)

    for pattern in sensitivePatterns {
      sanitized = replacing(pattern, in: sanitized, withTemplate: redacted)
    }
    sanitized = replacing(jsonSecretMember, in: sanitized, withTemplate: #""$1":"\#(redacted)""#)
    sanitized = replacing(urlQuery, in: sanitized, withTemplate: "$1?\(redacted)")
    sanitized = replacing(uploadID, in: sanitized, withTemplate: redacted)

    sanitized = replacing(didPattern, in: sanitized) { did in
      did.utf16.count <= didPrefixLength ? did : String(did.prefix(didPrefixLength)) + ellipsis
    }
    sanitized = replacing(base64URLRun, in: sanitized) { run in
      matchesWhole(typeName, run) ? run : redacted
    }
    return cut == nil ? sanitized : sanitized + ellipsis
  }

  /// `error` as one sanitized line: its type name, then its message, sanitized, when it has one.
  ///
  /// Interpolating an error writes whatever its description holds, and errors are a routine
  /// carrier of the data this type exists to keep out of the log: a decoder echoes the offending
  /// document, a Navia error echoes DIDs and envelopes, a URL error echoes its URL. The type name
  /// is what triage reads; the message goes through `sanitize(_:)`.
  ///
  /// The name is the error's type name without its module (`DecodingError`), or the Android class
  /// name of an `AppError`'s kind (`NetworkError`); an error that is a `NameOnlyError` writes its
  /// `failureName` and nothing else. The message is text someone wrote, as a
  /// throwable's `message` is on Android: an `AppError`'s message, a `LocalizedError`'s
  /// `errorDescription`, or the description of an error whose type writes its own
  /// (`CustomStringConvertible`, `CustomDebugStringConvertible`). The description of any other
  /// error is reflected from its stored values, so it would carry a key or a nonce held in an
  /// associated value or a stored property whole; such an error writes only the name of its case
  /// (`unwrapFailed`), and nothing when it is not an enum. A description that only repeats the type
  /// name counts as no message.
  ///
  /// - Returns: `"Name"` when there is no message, otherwise `"Name: <sanitized message>"`.
  public static func describeError(_ error: any Error) -> String {
    let name: String
    let message: String
    if let named = error as? any NameOnlyError {
      name = named.failureName
      message = ""
    } else if let appError = error as? AppError {
      name = appError.kind.rawValue
      message = appError.message
    } else {
      name = String(describing: type(of: error))
      message = errorMessage(error, name: name)
    }
    return message.isEmpty ? name : "\(name): \(sanitize(message))"
  }

  /// What `describeError(_:)` writes after the name of `error`, unsanitized.
  private static func errorMessage(_ error: any Error, name: String) -> String {
    if let localized = error as? any LocalizedError, let description = localized.errorDescription {
      return description
    }
    // Checked on the metatype: the compiler takes `error is any CustomStringConvertible` to be
    // always true, as every error bridges to `NSError`, while at run time a Swift error that does
    // not conform answers false.
    let errorType = type(of: error)
    guard
      errorType is any CustomStringConvertible.Type
        || errorType is any CustomDebugStringConvertible.Type
    else {
      let reflected = Mirror(reflecting: error)
      guard reflected.displayStyle == .enum else { return "" }
      // A case with associated values is named by the label of the mirror's one child; a case
      // without them describes itself by its name alone.
      return reflected.children.first?.label ?? String(describing: error)
    }
    let description = String(describing: error)
    return description == name ? "" : description
  }

  /// The first `maxMessageLength` UTF-16 code units of `message`, or nil when it is no longer
  /// than that. When the cut falls inside a run of base64url characters, the part of the run
  /// before it goes as well: what is left of a blob id, a key, a hex nonce or a PIN could be too
  /// short for the rule that recognises it. A cut that would split a surrogate pair drops its
  /// first half too.
  private static func truncated(_ message: String) -> String? {
    let head = Array(message.utf16.prefix(maxMessageLength + 1))
    guard head.count > maxMessageLength else { return nil }
    var end = maxMessageLength
    if isBase64URL(head[end]) {
      while end > 0 && isBase64URL(head[end - 1]) { end -= 1 }
    }
    if end > 0 && UTF16.isLeadSurrogate(head[end - 1]) { end -= 1 }
    return String(decoding: head[..<end], as: UTF16.self)
  }

  private static func isBase64URL(_ unit: UTF16.CodeUnit) -> Bool {
    switch unit {
    case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x5F, 0x2D: true  // A-Z a-z 0-9 _ -
    default: false
    }
  }

  // MARK: - NSRegularExpression helpers

  /// The compiled `pattern`; the patterns are constants of this file, so one that does not compile
  /// is a programming error.
  private static func regex(
    _ pattern: String,
    caseInsensitive: Bool = false
  ) -> NSRegularExpression {
    do {
      return try NSRegularExpression(
        pattern: pattern,
        options: caseInsensitive ? [.caseInsensitive] : []
      )
    } catch {
      preconditionFailure("LogSanitizer pattern does not compile: \(pattern)")
    }
  }

  /// `text` with every match of `regex` replaced by `template` (`$1` is the first group).
  private static func replacing(
    _ regex: NSRegularExpression,
    in text: String,
    withTemplate template: String
  ) -> String {
    regex.stringByReplacingMatches(
      in: text,
      range: NSRange(location: 0, length: (text as NSString).length),
      withTemplate: template
    )
  }

  /// `text` with every match of `regex` replaced by what `transform` makes of the matched text.
  private static func replacing(
    _ regex: NSRegularExpression,
    in text: String,
    with transform: (String) -> String
  ) -> String {
    let string = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: string.length))
    guard !matches.isEmpty else { return text }
    var result = ""
    var location = 0
    for match in matches {
      result += string.substring(
        with: NSRange(location: location, length: match.range.location - location)
      )
      result += transform(string.substring(with: match.range))
      location = NSMaxRange(match.range)
    }
    result += string.substring(from: location)
    return result
  }

  /// Whether `regex` matches the whole of `text`.
  private static func matchesWhole(_ regex: NSRegularExpression, _ text: String) -> Bool {
    regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
      != nil
  }
}
