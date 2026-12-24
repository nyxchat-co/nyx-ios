/// How an inbound peer message arrived, written into the handler document by the pipeline.
///
/// A message in a ratchet frame (`navia-ratchet/1.0/msg`, navia's `docs/protocol.md`) reaches
/// the handlers as the inner message, with the outer envelope's proven sender, and is marked
/// `ratchet`. A frame that arrived without the ratchet is `bare`: the pipeline lets through only
/// the types of the allow-list (the `init` and the whistle handshake with an opener DID) and drops
/// every other, so a handler that must refuse a bare frame of a type that is bare in only one
/// place, such as a whistle `close`, asks `isBare`.
///
/// Like `received_at`, the field is the pipeline's to write: the document is built from the
/// unpacked fields, and nothing a peer sends can name it.
public enum InboundChannel {
  /// Top-level field of the handler document.
  public static let fieldChannel = "channel"

  public static let ratchet = "ratchet"
  public static let bare = "bare"

  /// Top-level field of the handler document: the outer `created_time` in seconds, which Navia's
  /// unpack checked is current. An `init` is ordered by it, and so is a contact's move to another
  /// DID.
  public static let fieldCreatedTime = "created_time"

  /// Whether `message` arrived without the ratchet: the pipeline marked it `bare`.
  public static func isBare(_ message: JSONObject) -> Bool {
    message.optString(fieldChannel) == bare
  }

  /// Whether `message` came through the ratchet.
  public static func isRatchet(_ message: JSONObject) -> Bool {
    message.optString(fieldChannel) == ratchet
  }

  /// The outer `created_time` of `message` in seconds, or nil when the pipeline wrote none.
  public static func createdTime(of message: JSONObject) -> Int64? {
    message.has(fieldCreatedTime) ? message.optLong(fieldCreatedTime) : nil
  }
}
