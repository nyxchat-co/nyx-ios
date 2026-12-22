import GRDB

/// The pin columns of one `messages` row, read as one value: `at` is the counter of the newest pin
/// frame about the message, kept after an unpin so an older frame that arrives late changes
/// nothing; `until` is nil when the message is not pinned, 0 for a pin that does not end, and
/// otherwise when the pin ends in milliseconds since 1970; `by` is the DID of whoever sent the
/// newest frame, also after an unpin, which breaks a tie of two equal counters.
///
/// Its description names nothing: the ids and DIDs name a message and a person in a chat.
public struct MessagePinRecord: Codable, Hashable, Sendable, FetchableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public var messageId: String
  public var at: Int64
  public var until: Int64?
  public var by: String?

  public init(messageId: String, at: Int64, until: Int64?, by: String?) {
    self.messageId = messageId
    self.at = at
    self.until = until
    self.by = by
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case messageId = "message_id"
    case at
    case until
    case by
  }

  /// The columns of `messages` that make a `MessagePinRecord`.
  static let columns =
    "id AS message_id, pinned_at AS at, pinned_until AS until, pinned_by AS by"

  public var description: String { "MessagePinRecord(redacted)" }

  public var debugDescription: String { description }
}
