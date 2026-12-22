/// A DIDComm message as `NaviaManager.unpackIfOpen` hands it over: the fields of Navia's
/// `UnpackedMessage`, so the domain does not depend on the bindings.
///
/// Navia returns one only with its sender proven (an authcrypt layer whose key is the `from`'s) and
/// with `created_time` and `expires_time` set and current, so `from` is never empty and never taken
/// from an unproven frame, and nothing here says whether to trust it.
///
/// Its description names its type only, so a message never leaks a DID, an id or its body into a
/// log.
public struct UnpackedMessage: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The message id.
  public var id: String
  /// The protocol message type URI.
  public var msgType: String
  /// The body: JSON text for an object or array body, plain text for a string body.
  public var body: String
  /// The proven sender DID.
  public var from: String
  /// The recipient DIDs.
  public var to: [String]
  /// When the sender created the message, in seconds since the Unix epoch.
  public var createdTime: UInt64
  /// When the message stops being valid, in seconds since the Unix epoch.
  public var expiresTime: UInt64

  public init(
    id: String,
    msgType: String,
    body: String,
    from: String,
    to: [String],
    createdTime: UInt64,
    expiresTime: UInt64
  ) {
    self.id = id
    self.msgType = msgType
    self.body = body
    self.from = from
    self.to = to
    self.createdTime = createdTime
    self.expiresTime = expiresTime
  }

  public var description: String { "UnpackedMessage" }

  public var debugDescription: String { description }
}
