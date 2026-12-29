import NyxProtocol

/// The text rules the app's composers apply before a message leaves the device
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"), and the byte budget every
/// chat text is held to so that its frames fit the app's frame budget
/// (`docs/protocols/attachments.md`, "Limits").
///
/// Lengths are counted in UTF-16 units, as Android's `String.length` counts them, and whitespace is
/// what Kotlin's `Char.isWhitespace` calls whitespace, so a draft measures the same on both
/// platforms.
public enum MessageText {
  /// The most text a whistle carries: `open` text and every basic message inside a whistle
  /// thread. The organisation gateway ACKs and drops a longer one with no receipt.
  ///
  /// Counted in UTF-16 units. The gateway counts Unicode scalar values, and a string always has at
  /// least as many UTF-16 units as scalar values, so every text this count accepts fits the
  /// gateway's limit too. A character outside the Basic Multilingual Plane (most emoji) counts twice
  /// here.
  public static let maxWhistleTextLength = 16_000

  /// The most a chat message's text may take on the wire: 192 KiB of the JSON string Navia writes
  /// the body as (`wireBytes`). Checked before the row is stored, in every kind of conversation;
  /// direct and group chats have no character limit, so this is their only one.
  ///
  /// It keeps every frame a chat message is packed into under the app's frame budget of 768 KiB
  /// (`AppConstants.WebSocket.maxFrameBytes`, `docs/protocols/attachments.md`, "Limits"), so a text
  /// the socket write would refuse is refused on Send instead, with the draft kept. Between DIDs
  /// the app mints, a frame is about `body × 64/27 + 12 840` bytes: the body is base64url-encoded
  /// three times (signed, encrypted for the recipient, then wrapped in a forward encrypted for the
  /// mediator), and navia-server's `tests/frame_budget.rs` measurements give the fixed part. At
  /// this budget that is about 478 900 bytes. A text that starts with `{` or `[` and parses as JSON
  /// leaves as the value Navia re-serialises, which is at most 5/4 of the text's UTF-8 size
  /// (navia-server `DEPLOYMENT.md`), so about 595 400 bytes. Either way at least 191 000 bytes are
  /// left for a recipient DID longer than the ones the app mints.
  ///
  /// A whistle text is far inside it: `maxWhistleTextLength` UTF-16 units take at most 96 000
  /// bytes.
  public static let maxChatTextBytes = 192 * 1_024

  /// The most bytes one UTF-16 unit takes in `wireBytes`: a control character's six-byte escape.
  private static let maxBytesPerUnit = 6

  private static let nul: Unicode.Scalar = "\u{0}"

  /// `text` with every U+0000 removed and every other character kept exactly as written.
  ///
  /// The single definition of the rule, `WireLimits.withoutNul`, by which the Navia layer strips
  /// U+0000 from every body right before it is packed, so the composers measure a draft by
  /// exactly the rule its body leaves the device under. nyx-android defines it here and has
  /// `WireLimits` call it; NyxProtocol, which holds `WireLimits`, cannot import the domain.
  ///
  /// Returns `text` as it is when it holds no U+0000.
  public static func withoutNul(_ text: String) -> String {
    WireLimits.withoutNul(text)
  }

  /// What the start-a-whistle composer sends: U+0000 removed, then trimmed.
  ///
  /// Empty when `typed` holds only U+0000 and whitespace. The order matters: U+0000 is not
  /// whitespace, so trimming first would keep the space in `"\u{0} hi"`.
  public static func sendable(_ typed: String) -> String {
    KotlinText.trim(withoutNul(typed))
  }

  /// Whether `typed` holds anything besides U+0000 and whitespace: the same answer as
  /// `!sendable(typed).isEmpty` without building the string.
  public static func hasText(_ typed: String) -> Bool {
    typed.unicodeScalars.contains { $0 != nul && !KotlinRules.isWhitespace($0) }
  }

  /// UTF-16 units `content` occupies on the wire.
  ///
  /// A chat message is stored as typed and loses its U+0000 only when the repository packs it, so
  /// the body that leaves is `withoutNul(content)`. This is that body's length, counted without
  /// building it.
  public static func wireLength(_ content: String) -> Int {
    content.utf16.count - content.utf16.lazy.filter { $0 == 0 }.count
  }

  /// Bytes `content` takes as the JSON string serde_json writes the body as, counted without
  /// building it.
  ///
  /// - U+0000 takes nothing: the repository removes it before the body is packed (`withoutNul`).
  /// - A quote, a backslash and the five control characters JSON names (backspace, tab, newline,
  ///   form feed, carriage return) take two bytes.
  /// - Every other character below U+0020 takes six: a backslash, `u` and four hex digits.
  /// - Everything else takes its UTF-8 length: a character outside the Basic Multilingual Plane
  ///   four bytes.
  ///
  /// A Swift string holds no unpaired surrogate (one read from UTF-16 becomes U+FFFD), so the
  /// three bytes Android counts for an unpaired surrogate are the three of U+FFFD here.
  public static func wireBytes(_ content: String) -> Int64 {
    wireBytes(content, stopAbove: Int64.max)
  }

  /// Whether `content` is over `maxChatTextBytes` by `wireBytes`.
  ///
  /// A text short enough to fit even at six bytes a unit, at most 32 768 units, is answered from
  /// its length; a longer one is measured only until it passes the budget.
  public static func isOverChatBudget(_ content: String) -> Bool {
    if content.utf16.count * maxBytesPerUnit <= maxChatTextBytes { return false }
    return wireBytes(content, stopAbove: Int64(maxChatTextBytes)) > Int64(maxChatTextBytes)
  }

  /// Whether a chat text that came from the wire is longer than any composer lets one be. U+0000
  /// counts here, since a sender takes it out, and a text that is itself JSON may have grown by a
  /// quarter on the way (`maxChatTextBytes`).
  public static func isOverReceivedBudget(_ content: String) -> Bool {
    let first = content.unicodeScalars.first { !KotlinRules.isWhitespace($0) }
    let budget = first == "{" || first == "[" ? maxChatTextBytes / 4 * 5 : maxChatTextBytes
    return content.utf16.count > budget
      || wireBytes(content, stopAbove: Int64(budget)) > Int64(budget)
  }

  /// `wireBytes`, returning as soon as the count passes `stopAbove`.
  private static func wireBytes(_ content: String, stopAbove: Int64) -> Int64 {
    var bytes: Int64 = 0
    for scalar in content.unicodeScalars {
      bytes += Int64(scalarBytes(scalar))
      if bytes > stopAbove { return bytes }
    }
    return bytes
  }

  /// What `scalar` takes in serde_json's string.
  private static func scalarBytes(_ scalar: Unicode.Scalar) -> Int {
    switch scalar.value {
    case 0: 0
    case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D: 2
    case 0x01...0x1F: maxBytesPerUnit
    case 0x20...0x7F: 1
    case 0x80...0x7FF: 2
    case 0x800...0xFFFF: 3
    default: 4
    }
  }

}
