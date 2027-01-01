/// A frame packed from a whistle account, for the whistle link's socket and no other.
///
/// It is not a `RoutedFrame` and its text is not public: the frame leaves only through
/// `write(using:)`, which the whistle link calls with its own socket, so no send function of the
/// main socket takes one, by type. `NaviaManager.packWhistle*` are the only producers, and they
/// pack for a whistle account alone.
public struct WhistlePacked: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// The account the frame was packed from, which is the link that may write it.
  public let whistleDid: String

  /// The id the mediator's ACK or NACK names, for a routed frame; nil for a direct one.
  public let ackId: String?

  /// The peer's DID a mailbox's forward is for (`RoutedFrame.destination`); nil otherwise.
  public let destination: String?

  private let text: String

  init(whistleDid: String, text: String, ackId: String?, destination: String? = nil) {
    self.destination = destination
    self.whistleDid = whistleDid
    self.text = text
    self.ackId = ackId
  }

  /// The frame's length in characters.
  public var length: Int { text.utf16.count }

  /// Hands the frame to `sink`, the socket of one whistle link; the result is the sink's.
  public func write<Result>(using sink: (String) async throws -> Result) async rethrows -> Result {
    try await sink(text)
  }

  /// The size only: the frame is ciphertext for a peer or the mediator.
  public var description: String { "WhistlePacked(length=\(length))" }

  public var debugDescription: String { description }
}
