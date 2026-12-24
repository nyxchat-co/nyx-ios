import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// The main device's answer to a sender whose device list of ours is out of date (navia's
/// `docs/protocol.md`, 2.7 and 7.7): nyx-android's `StaleListRelay`.
///
/// Every inner message names the tag of the list of the recipient account's devices that its
/// sender used (`dl`). The main device receives every message, whatever the list: when the tag is
/// not the tag of our current list of the root the message was sent to, the sender missed the
/// devices added since. The message is relayed to the other devices of ours as a `recv` item,
/// where the handlers dedupe it with the copy a device already got, and the sender is owed the
/// current list as a quiet `devices` row, which goes behind the next frame to it.
///
/// A linked device relays nothing, an account with one device has no list, and a type that is not
/// a message between two people (a receipt, a roster) is not relayed.
public final class StaleListRelay: Sendable {
  private let devices: DeviceStore
  private let conversations: ConversationStore
  private let groupMembers: GroupMemberStore
  private let outbox: SyncOutbox
  private let oweList:
    @Sendable (_ conversationId: String, _ recipient: String, _ list: DevicesBody)
      async throws -> Void
  private let clock: any NyxClock

  public init(
    devices: DeviceStore, conversations: ConversationStore, groupMembers: GroupMemberStore,
    outbox: SyncOutbox,
    oweList: @escaping @Sendable (String, String, DevicesBody) async throws -> Void,
    clock: any NyxClock = SystemClock()
  ) {
    self.devices = devices
    self.conversations = conversations
    self.groupMembers = groupMembers
    self.outbox = outbox
    self.oweList = oweList
    self.clock = clock
  }

  /// Looks at the peer message `messageJson` (a handler document) and relays it when its sender
  /// used a stale list.
  public func check(messageJson: String) async throws {
    guard let json = try? JSONObject(parsing: messageJson),
      let type = json.optNonEmptyString("type"), SyncInner.relayed.contains(type),
      let id = json.optNonEmptyString("id"), let from = json.optNonEmptyString("from"),
      let ourRoot = json.optJSONArray("to")?.optNonEmptyString(0),
      let text = bodyText(json.opt("body"))
    else { return }
    let own = try await devices.ownDevices()
    guard !own.isEmpty, !own.contains(where: { $0.main }),
      let list = try await devices.list(root: ourRoot), list.own,
      json.optNonEmptyString(InboundMessageJson.fieldDl) != list.tag,
      let conversationId = try await conversation(of: from)
    else { return }

    let receivedAt =
      json.has(InboundReceivedAt.fieldReceivedAt)
      ? json.optLong(InboundReceivedAt.fieldReceivedAt) : clock.currentTimeMillis
    // The time the sender wrote, not the one it arrived at, when the sealed message named one
    let created =
      json.has(InboundMessageJson.fieldInnerCreated)
      ? json.optLong(InboundMessageJson.fieldInnerCreated) : receivedAt
    let inner = SyncInner.inner(id: id, type: type, body: text, createdTime: created)
    try await outbox.relay(
      conversationId: conversationId, from: from, receivedAt: receivedAt, inner: inner)
    let recipient = json.optNonEmptyString(InboundMessageJson.fieldVia) ?? from
    try await oweList(conversationId, recipient, DevicesBody(list: list.blob, bundles: []))
  }

  private func bodyText(_ body: JSONValue?) -> String? {
    switch body {
    case .string(let text): text
    case .object(let object): object.serialized()
    case .array(let array): array.serialized()
    default: nil
    }
  }

  /// The chat a message from the peer root `from` belongs in: the direct chat that has it as the
  /// other participant, or the group it is a member of.
  private func conversation(of from: String) async throws -> String? {
    for record in try await conversations.findAnyConversationCandidates(from)
    where record.type == ConversationType.direct.rawValue {
      let conversation = ConversationMapper.toDomainModel(record)
      if conversation.participants.contains(where: { !$0.isCurrentUser && $0.userId == from }) {
        return record.id
      }
    }
    return try await groupMembers.findAllRowsByGroupDid(from)
      .first { !$0.isSelf && $0.leftAt == nil }?.groupId
  }
}
