/// The `chat-delete` frame, `https://didcomm.org/navia/1.0/chat-delete`, with the body `{}`: the
/// sender asks the peer of a direct chat to delete the conversation it holds with that DID. It
/// names no conversation; the receiver resolves the proven sender to its one direct chat.
public enum ChatDeleteCodec {
  /// The DIDComm document of a `chat-delete` frame from `from` to `to`, under a fresh id: a
  /// message of its own, so the inbound journal never takes it for a duplicate. The pack stamps its
  /// times, so the frame is built again at each send and never kept.
  public static func frame(from: String, to: String, id: String = WireLimits.newID()) -> String {
    ControlEnvelope.frame(.chatDelete, body: JSONObject(), from: from, to: to, id: id)
  }
}
