import GRDB

/// A row of `message_reactions`: nyx-android's `MessageReactionEntity`, one person's reaction to
/// one message. `emoji` is nil for a removal: the row stays, so an older add that arrives late
/// cannot bring the reaction back. `at` is the reactor's counter and orders their reactions to the
/// message.
///
/// Its description names nothing: the ids and DIDs name a message and a person in a chat.
public struct MessageReactionRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "message_reactions"

  public var messageId: String
  public var reactorDid: String
  public var emoji: String?
  public var at: Int64

  public init(messageId: String, reactorDid: String, emoji: String?, at: Int64) {
    self.messageId = messageId
    self.reactorDid = reactorDid
    self.emoji = emoji
    self.at = at
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case messageId = "message_id"
    case reactorDid = "reactor_did"
    case emoji
    case at
  }

  public var description: String { "MessageReactionRecord(redacted)" }

  public var debugDescription: String { description }
}
