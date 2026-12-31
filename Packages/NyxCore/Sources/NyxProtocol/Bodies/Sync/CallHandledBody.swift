import NyxFoundation

/// The body of a `gcall-handled`: the person turned a call down, or joined a group call, on one of
/// their devices, and the others are to stop ringing for it. It goes between the devices of one
/// account only, as the inner message of a `sync sent` item of the call's chat.
public struct CallHandledBody: Sendable, Equatable {
  public enum How: String, Sendable {
    case joined, declined
  }

  /// The group of a group call; nil for a one-to-one call, which the body does not name a group of.
  public var groupId: String?
  public var callId: String
  public var how: How

  public init(groupId: String? = nil, callId: String, how: How) {
    self.groupId = groupId
    self.callId = callId
    self.how = how
  }

  /// `{"group_id", "call_id", "how"}`, without `group_id` for a one-to-one call.
  public func encoded() -> JSONObject {
    var body = JSONObject()
    if let groupId { body.put("group_id", groupId) }
    body.put("call_id", callId)
    body.put("how", how.rawValue)
    return body
  }

  /// What `body` carries, or nil when it is not an object, `call_id` is missing or empty, `how` is
  /// not one of the two, or a `group_id` is there and names nothing.
  public static func decode(_ body: JSONValue?) -> CallHandledBody? {
    guard let body = body?.objectValue, let callId = body.optNonEmptyString("call_id"),
      let how = How(rawValue: body.optString("how"))
    else { return nil }
    let groupId = body.optNonEmptyString("group_id")
    if body.has("group_id") && groupId == nil { return nil }
    return CallHandledBody(groupId: groupId, callId: callId, how: how)
  }
}
