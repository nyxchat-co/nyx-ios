/// The DIDComm message id rule of `docs/protocols/whistles.md`, "Transport: one socket over Tor per
/// whistle": 1 to 128 printable ASCII characters, `!` through `~`. nyx-android's
/// `domain/model/MessageId.kt`, for the ids a body carries: the `ids` of a `delivered` receipt and
/// the `message` of a `fetch-status`, and the rule NyxDomain's `MessageId` applies.
///
/// The length is counted in UTF-8 bytes, the gateway's count. An id that passes is ASCII only, so
/// it has as many UTF-16 units, Android's `String.length`; one that is not ASCII fails either way.
public enum MessageIdRule {
  /// The longest id, in characters: the organisation gateway's `MAX_MESSAGE_ID_CHARS`.
  public static let maxCharacters = 128

  /// Whether `id` has 1 to 128 characters, each of them `!` through `~`.
  public static func isValid(_ id: String) -> Bool {
    let units = id.utf8
    return (1...maxCharacters).contains(units.count)
      && units.allSatisfy { (UInt8(ascii: "!")...UInt8(ascii: "~")).contains($0) }
  }
}
