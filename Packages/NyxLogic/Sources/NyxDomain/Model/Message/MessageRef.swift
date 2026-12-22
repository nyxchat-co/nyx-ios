/// Whose message a reference means: the DID it travelled under (`Message.wireSenderId`) and the
/// DIDComm id its sender gave it. An id is unique per sender, not across senders, so a quote, a
/// receipt or a delete that names a message by its id alone could mean another sender's: nyx-android's
/// `MessageRef`.
///
/// Its description names nothing: the DIDs and ids are the metadata this app protects.
public struct MessageRef: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  public var senderId: String
  public var wireId: String

  public init(senderId: String, wireId: String) {
    self.senderId = senderId
    self.wireId = wireId
  }

  public var description: String { "MessageRef(redacted)" }

  public var debugDescription: String { description }
}
