/// One person's reaction to one message: nyx-android's `MessageReaction`. `reactorDid` is the DID
/// the reaction came from in the chat, ours included, and `at` the reactor's counter, which orders
/// the reactions of a message. A removed reaction is not one.
///
/// Its description names nothing: it holds a message and a person in a chat.
public struct MessageReaction: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var messageId: String
  public var reactorDid: String
  public var emoji: String
  public var at: Int64

  public init(messageId: String, reactorDid: String, emoji: String, at: Int64) {
    self.messageId = messageId
    self.reactorDid = reactorDid
    self.emoji = emoji
    self.at = at
  }

  public var description: String { "MessageReaction(redacted)" }

  public var debugDescription: String { description }
}
