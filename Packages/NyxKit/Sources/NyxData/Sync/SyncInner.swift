import Foundation
import NyxFoundation
import NyxProtocol

/// The inner message a `sent` or `recv` item carries, `{id, type, body, created_time}`: what the
/// ratchet seals, with a text `body` (the JSON text of an object for a control frame). Where the
/// handlers read a frame, it is the handler document `InboundMessageJson` builds.
enum SyncInner {
  /// The inner message of the DIDComm document `envelope`, written at `createdTime`; nil when the
  /// document has no id, type or body.
  static func of(envelope: String, createdTime: Int64) -> JSONObject? {
    guard let document = try? JSONObject(parsing: envelope),
      let id = document.optNonEmptyString("id"), let type = document.optNonEmptyString("type"),
      let text = text(of: document)
    else { return nil }
    return inner(id: id, type: type, body: text, createdTime: createdTime)
  }

  /// The `body` of `message` as text. Android 1.0.0 sends a control frame's body as the object
  /// itself, in an inner message too.
  static func text(of message: JSONObject) -> String? {
    switch message.opt("body") {
    case .string(let value): value
    case .object(let object): object.serialized()
    case .array(let array): array.serialized()
    default: nil
    }
  }

  static func inner(id: String, type: String, body: String, createdTime: Int64) -> JSONObject {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", type)
    json.put("body", body)
    json.put("created_time", createdTime)
    return json
  }

  /// The handler document of `inner` as a frame from `from` to `to`, received at `receivedAt`;
  /// `late` marks it as one that notifies nobody (`InboundMessageJson.fieldLate`).
  static func document(
    _ inner: JSONObject, from: String, to: [String], receivedAt: Int64, late: Bool = false
  ) -> String? {
    guard let id = inner.optNonEmptyString("id"), let type = inner.optNonEmptyString("type"),
      let body = text(of: inner)
    else { return nil }
    var document = InboundMessageJson.build(
      id: id, type: type, from: from, to: to, body: body, receivedAt: receivedAt,
      channel: InboundChannel.ratchet)
    if late { document.put(InboundMessageJson.fieldLate, true) }
    return InboundMessageJson.render(document)
  }

  /// The types a message between two people can be, and so what an own device applies for a peer
  /// or for us: the chat message, its attachment descriptor, the control frames of a message, the
  /// name and picture of a person or a group, a group's roster and the start of its call.
  static let relayed: Set<String> = [
    DIDCommType.basicMessage.rawValue, DIDCommType.attachment.rawValue,
    DIDCommType.reaction.rawValue, DIDCommType.pin.rawValue, DIDCommType.messageEdit.rawValue,
    DIDCommType.messageDelete.rawValue, DIDCommType.chatTimer.rawValue,
    DIDCommType.profile.rawValue, DIDCommType.groupInfo.rawValue,
    DIDCommType.groupMembers.rawValue, DIDCommType.gcallStart.rawValue,
  ]
}
