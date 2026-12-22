import NyxProtocol

/// A message that is pinned in its chat, with what the banner shows of it: who sent it
/// (`senderId`, as the bubble attributes it), what kind of message it is and its text or caption.
/// `until` is when the pin ends in milliseconds since 1970, 0 for never; `at` is the counter of the
/// pin frame, which orders the pins of a chat.
///
/// Its description names nothing: it holds a message and a person in a chat.
public struct MessagePin: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  public var messageId: String
  public var senderId: String
  public var kind: ReplyKind
  public var text: String
  public var until: Int64
  public var at: Int64

  public init(
    messageId: String, senderId: String, kind: ReplyKind, text: String, until: Int64, at: Int64
  ) {
    self.messageId = messageId
    self.senderId = senderId
    self.kind = kind
    self.text = text
    self.until = until
    self.at = at
  }

  /// Whether the pin still holds at `now`.
  public func isActive(at now: Int64) -> Bool { PinRules.isActive(until: until, now: now) }

  public var description: String { "MessagePin(redacted)" }

  public var debugDescription: String { description }
}
