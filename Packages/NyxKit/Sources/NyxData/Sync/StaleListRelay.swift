import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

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
/// A message the mediator took within the last `liveMs` by our clock shows that its sender is
/// connected: the row leaves right behind it and wakes nobody. One with no time, or an older one,
/// leaves the row quiet.
///
/// A device with no DID under that root got no copy whatever the sender named, so it is relayed
/// to as well. At Maximum a device makes its DID in a chat some time after it is linked, and what
/// is relayed waits for it (`SyncOutbox`).
///
/// A linked device relays nothing, an account that never had one has no list, and a type that is
/// not a message between two people (a receipt, a roster) is not relayed.
///
/// The sender of a `gcall-start` with a stale tag may seat a removed device in the call it
/// started, so the row it is owed leaves at once.
/// At Maximum it waits as every other quiet row does: a frame to one chat alone there would tell
/// the mediator which pair the start came over.
public final class StaleListRelay: AppLockCleanup {
  private static let liveMs: Int64 = 10_000

  private let devices: DeviceStore
  private let conversations: ConversationStore
  private let groupMembers: GroupMemberStore
  private let outbox: SyncOutbox
  private let oweList:
    @Sendable (_ conversationId: String, _ recipient: String, _ list: DevicesBody)
      async throws -> Void
  private let release: @Sendable (_ conversationId: String, _ recipient: String) async -> Bool
  private let clock: any NyxClock
  /// The recipients and list tags a list has already been released to, since the app started or was
  /// locked.
  let released = OSAllocatedUnfairLock(initialState: Set<[String?]>())

  /// The erase of this phone: what the erased account sent says nothing of the next one.
  public func forgetReleased() {
    released.withLock { $0 = [] }
  }

  @MainActor public func onLocked() { forgetReleased() }

  public init(
    devices: DeviceStore, conversations: ConversationStore, groupMembers: GroupMemberStore,
    outbox: SyncOutbox,
    oweList: @escaping @Sendable (String, String, DevicesBody) async throws -> Void,
    release: @escaping @Sendable (String, String) async -> Bool,
    clock: any NyxClock = SystemClock()
  ) {
    self.devices = devices
    self.conversations = conversations
    self.groupMembers = groupMembers
    self.outbox = outbox
    self.oweList = oweList
    self.release = release
    self.clock = clock
  }

  /// Looks at the peer message `messageJson` (a handler document) and relays it when its sender
  /// used a stale list. `newCall` says that it started a group call not known here.
  public func check(messageJson: String, newCall: Bool) async throws {
    guard let json = try? JSONObject(parsing: messageJson),
      let type = json.optNonEmptyString("type"), SyncInner.relayed.contains(type),
      let id = json.optNonEmptyString("id"), let from = json.optNonEmptyString("from"),
      let ourRoot = json.optJSONArray("to")?.optNonEmptyString(0),
      let text = bodyText(json.opt("body"))
    else { return }
    let callStart = type == DIDCommType.gcallStart.rawValue
    let own = try await devices.ownDevices()
    // With the last device removed there is nobody to relay to, and the sender is still owed the
    // list
    guard !own.contains(where: { $0.main }) else { return }
    let list = try await devices.list(root: ourRoot).flatMap { $0.own ? $0 : nil }
    // The list the sender missed, when it named another than ours
    let missed = list.flatMap {
      json.optNonEmptyString(InboundMessageJson.fieldDl) == $0.tag ? nil : $0
    }
    var owed = own
    if missed == nil {
      // A device is served by the sender once our signed list names its DID, not once it is filed
      let named = list.map { DeviceListBlob.devices(of: $0.blob) } ?? []
      owed = []
      for device in own {
        if try await !holdsDid(device, under: ourRoot, among: named) { owed.append(device) }
      }
      if owed.isEmpty { return }
    }
    guard let conversationId = try await conversation(of: from) else { return }
    // A hidden chat is each device's own: it is relayed for a stale list only, and at Maximum only
    // to a device that has a DID in it
    if try await conversations.getConversationById(conversationId)?.isHidden == true {
      if missed == nil { return }
      if await outbox.isPerConversation() {
        var filed: [OwnDeviceRecord] = []
        for device in owed {
          if try await holdsDid(device, under: ourRoot, among: nil) { filed.append(device) }
        }
        owed = filed
      }
    }

    // The time this device files it at, which a message sent again keeps from when it was written
    let receivedAt = InboundReceivedAt.timestampOf(json, now: clock.currentTimeMillis)
    // The time the sender wrote, not the one it arrived at, when the sealed message named one
    let created =
      json.has(InboundMessageJson.fieldInnerCreated)
      ? json.optLong(InboundMessageJson.fieldInnerCreated) : receivedAt
    let inner = SyncInner.inner(id: id, type: type, body: text, createdTime: created)
    try await outbox.relay(
      conversationId: conversationId, from: from, receivedAt: receivedAt, inner: inner,
      to: owed)
    guard let list = missed else { return }
    let recipient = json.optNonEmptyString(InboundMessageJson.fieldVia) ?? from
    try await oweList(conversationId, recipient, DevicesBody(list: list.blob, bundles: []))
    // Only a call new here or a live message, and once for each recipient and list: what is sent
    // again and again makes this phone answer once. At Maximum the row waits
    let due = callStart ? newCall : isLive(json)
    if due, !(await outbox.isPerConversation()),
      released.withLock({ $0.insert([recipient, list.tag]).inserted })
    {
      // Spent only by a row that went: one that could not leave is tried again by the next
      if !(await release(conversationId, recipient)) {
        released.withLock { _ = $0.remove([recipient, list.tag]) }
      }
    }
  }

  private func isLive(_ json: JSONObject) -> Bool {
    guard let received = InboundReceivedAt.of(json) else { return false }
    return abs(clock.currentTimeMillis - received) <= Self.liveMs
  }

  /// Whether `device` has a DID filed under `root`, one of `named` when that is given.
  private func holdsDid(
    _ device: OwnDeviceRecord, under root: String, among named: [String]?
  ) async throws -> Bool {
    try await devices.devices(ownedBy: device.id).contains { row in
      KotlinText.equals(row.rootDid, root)
        && named.map { $0.contains { KotlinText.equals($0, row.deviceDid) } } ?? true
    }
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
