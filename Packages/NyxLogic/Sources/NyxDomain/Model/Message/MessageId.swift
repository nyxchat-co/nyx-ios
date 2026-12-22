internal import NyxProtocol

/// The DIDComm message id rule of `docs/protocols/whistles.md`, "Transport: one socket over Tor per
/// whistle": 1 to `maxChars` printable ASCII characters, `!` through `~`.
///
/// The id is the receiver's storage and de-duplication key. The organisation gateway holds
/// every inbound id to this rule (`validate_message_id` in the organisation gateway
/// `src/whistle/protocol.rs`) and ACKs and drops, unread, a message whose id falls outside it. The
/// app applies the same rule as a receiver: the inbound dispatch drops such a message with an ACK
/// before its first database write, checking only the top-level id. Basic messages and the whistle
/// accept and close check their top-level id again for a frame that reaches them past that gate. A
/// `delivered` receipt checks each of its `body.ids`, which the gate never sees, before it caps
/// them at 256.
///
/// Every id the app mints is a UUID v4 string (36 characters), which the rule admits. The rule
/// itself is NyxProtocol's `MessageIdRule`, which the body codecs hold the ids of a body to, so
/// the domain, the data layer and the codecs share one definition, as Android's handlers and data
/// layer share `MessageId`.
public enum MessageId {
  /// The longest id, in characters: the gateway's `MAX_MESSAGE_ID_CHARS`.
  public static let maxChars = MessageIdRule.maxCharacters

  /// True when `id` has 1 to `maxChars` characters and every one of them is printable ASCII (`!`
  /// through `~`).
  ///
  /// Once every character is ASCII each is a single byte and a single UTF-16 unit, so the length
  /// checked is at once Android's `String.length` and the gateway's byte count.
  public static func isValid(_ id: String) -> Bool {
    MessageIdRule.isValid(id)
  }
}
