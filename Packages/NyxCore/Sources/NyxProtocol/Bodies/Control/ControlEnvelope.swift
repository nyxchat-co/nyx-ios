/// The DIDComm document a control frame leaves as: `{"id", "type", "from", "to", "body"}`.
///
/// The frame is a message of its own, under a fresh `id` and never the id of the message or chat
/// it is about, or the inbound journal would take it for a duplicate of that message. The pack
/// stamps its times, so a frame is built again at each send and never kept.
public enum ControlEnvelope {
  /// The document of a `type` frame from `from` to `to` carrying `body`.
  public static func frame(
    _ type: DIDCommType, body: JSONObject, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", type.rawValue)
    json.put("from", from)
    json.put("to", JSONArray([to]))
    json.put("body", body)
    return json.serialized() ?? ""
  }
}
