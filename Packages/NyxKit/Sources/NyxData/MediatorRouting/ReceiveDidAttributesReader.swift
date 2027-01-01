import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// Works out what one advertise of one of our DIDs says (`docs/protocols/push.md`, "Advertise
/// attributes and hints") from what the database holds at the moment it is asked: nyx-android's
/// `data/repository/ReceiveDidAttributesReader.kt`, the advertise writer's
/// `ReceiveDidAttributesReading`. The writer asks under the DID's lock, right before it writes, so
/// a mute, a conversation turning ACTIVE or a delete made since the request was queued is what goes
/// out.
///
/// The attributes are those with push allowed; the writer applies the level, and the
/// features of the connection. Per DID:
/// - an ACTIVE DIRECT conversation and our group DID: `chat`, with a message wake unless muted
///   for always, callable, and `ring` only while the chat is neither muted nor hidden (a group also
///   at most `GroupCallLimits.ringMaxMembers` strong);
/// - a pending invite, and a PENDING DIRECT conversation younger than the invite TTL: `connection`
///   with a message wake;
/// - a DID nothing receives on any more: the closing advertise, for a change only.
///
/// A whistle DID is never advertised, so this reader knows none: a change to a whistle's row asks
/// for nothing. Our DID on a DIRECT row is the participant marked as us. In a group every member is a
/// participant, so our group DID is read from the member table instead. DIDs are compared on their
/// code units, as Kotlin's `==` compares them. Nothing here logs a DID.
public struct ReceiveDidAttributesReader: ReceiveDidAttributesReading {
  private let conversationStore: ConversationStore
  private let groupMemberStore: GroupMemberStore
  private let callStore: GRDBCallStore?
  private let deviceStore: DeviceStore?
  private let mailboxStore: MailboxStore?
  private let ringKeys: GroupRingKeyStore?
  private let mayCall: @Sendable (String) async -> Bool
  private let now: @Sendable () -> Int64

  public init(
    conversationStore: ConversationStore, groupMemberStore: GroupMemberStore,
    callStore: GRDBCallStore? = nil, deviceStore: DeviceStore? = nil,
    mailboxStore: MailboxStore? = nil, ringKeys: GroupRingKeyStore? = nil,
    mayCall: @escaping @Sendable (String) async -> Bool = { _ in true }
  ) {
    let clock = SystemClock()
    self.init(
      conversationStore: conversationStore, groupMemberStore: groupMemberStore,
      callStore: callStore, deviceStore: deviceStore, mailboxStore: mailboxStore,
      ringKeys: ringKeys, mayCall: mayCall, now: { clock.currentTimeMillis })
  }

  init(
    conversationStore: ConversationStore,
    groupMemberStore: GroupMemberStore,
    callStore: GRDBCallStore? = nil,
    deviceStore: DeviceStore? = nil,
    mailboxStore: MailboxStore? = nil,
    ringKeys: GroupRingKeyStore? = nil,
    mayCall: @escaping @Sendable (String) async -> Bool = { _ in true },
    now: @escaping @Sendable () -> Int64
  ) {
    self.conversationStore = conversationStore
    self.groupMemberStore = groupMemberStore
    self.callStore = callStore
    self.deviceStore = deviceStore
    self.mailboxStore = mailboxStore
    self.ringKeys = ringKeys
    self.mayCall = mayCall
    self.now = now
  }

  public func attributesFor(_ did: String, request: AdvertiseRequest) async throws
    -> AdvertiseAttrs?
  {
    // The link DID of another device of ours carries `sync` and nothing a phone is woken for
    // (navia's `docs/protocol.md`, 7.7): it is a chat DID that wakes nobody, whatever asks
    if try await isLinkDid(did) {
      return AdvertiseAttrs(didClass: .chat, wake: [])
    }
    switch request {
    case .opening(let didClass):
      return AdvertiseAttrs.of(didClass)
    case .listed(let source):
      return try await listed(did, source: source)
    case .changed:
      return try await stored(did) ?? AdvertiseAttrs.closing
    }
  }

  private func isLinkDid(_ did: String) async throws -> Bool {
    guard let deviceStore else { return false }
    return try await deviceStore.ownDevices().contains { $0.linkOurDid == did }
  }

  private func listed(_ did: String, source: ReceiveDidSource) async throws -> AdvertiseAttrs? {
    switch source {
    case .invite:
      // An invite's DID becomes the inviter's conversation DID; once that conversation is ACTIVE
      // the DID is advertised as the conversation (`docs/protocols/push.md`, "Advertise attributes
      // and hints", "connection is not sticky"), including in the moment before the accept burns
      // the invite.
      if let row = try await ownRow(did, type: .direct), row.status == .active,
        let attributes = await direct(row)
      {
        return attributes
      }
      return AdvertiseAttrs.of(.connection)

    case .conversation:
      return try await stored(did)
    }
  }

  /// Our DID on a DIRECT conversation, or our group DID: its attributes, or nil when it receives
  /// nothing any more. The new DID of a chat that is moving back to the main account is read as the
  /// mailbox the chat still speaks from, so it is callable and muted as the chat is from its first
  /// advertise, and a change to it is not taken for a closing one.
  private func stored(_ deviceOrRoot: String) async throws -> AdvertiseAttrs? {
    // A linked device advertises its own DID where the chat names the root
    let root =
      try await deviceStore?.thisDevices().first(where: { $0.deviceDid == deviceOrRoot })?.rootDid
      ?? deviceOrRoot
    let did = try await mailboxStore?.ownDidOfMove(to: root) ?? root
    // A DID of a linked device that no call is taken from is not advertised as one to ring
    let refused: Bool = if root == deviceOrRoot { false } else { !(await mayCall(deviceOrRoot)) }
    if let row = try await ownRow(did, type: .direct) {
      return await direct(row, takesCalls: !refused)
    }
    guard
      let groupId = try await groupMemberStore.findAllRowsByGroupDid(did)
        .first(where: { $0.isSelf })?.groupId,
      let group = try await conversationStore.getConversationById(groupId)
    else { return nil }
    // Its members ring it for a group call with the key it handed them, as a contact rings a
    // chat's DID: a sleeping app is woken only by a VoIP push (`docs/protocols/group-calls.md`,
    // "Ring wake")
    let chat = AdvertiseAttrs.of(.chat, muted: group.mutedUntil == .max)
    guard !refused, callStore != nil,
      let key = try await ringKeys?.key(groupId: groupId, did: deviceOrRoot)
    else { return chat }
    let rings =
      try await groupMemberStore.getMemberCount(groupId: groupId) <= GroupCallLimits.ringMaxMembers
      && AdvertiseAttrs.rings(mutedUntil: group.mutedUntil, hidden: group.isHidden, now: now())
    return chat.callable(
      groupVerifier: GroupCallRing.verifier(key: key, did: deviceOrRoot), rings: rings)
  }

  /// ACTIVE: `chat`; PENDING within the invite TTL: `connection`; anything else receives nothing.
  /// An `ACTIVE` conversation's DID is callable until its contact is blocked: the attributes bind
  /// the peer and carry `ring` beside the message wake while the chat is neither muted nor hidden
  /// (`docs/protocols/calls.md`, "Mediator control plane"). A blocked contact's DID is advertised
  /// muted, so a message of theirs wakes no device with an alert. So is the DID of a chat muted for
  /// always; a timed mute keeps the message wake and drops only `ring`, and the advertise watch
  /// sends the DID again when it ends.
  private func direct(_ row: Conversation, takesCalls: Bool = true) async -> AdvertiseAttrs? {
    switch row.status {
    case .active:
      let chat = AdvertiseAttrs.of(.chat, muted: row.mutedUntil == .max || row.blocked)
      guard callStore != nil, takesCalls, !row.blocked,
        let peer = row.participants.first(where: { !$0.isCurrentUser })?.userId
      else { return chat }
      return chat.callable(
        peer: peer,
        rings: AdvertiseAttrs.rings(mutedUntil: row.mutedUntil, hidden: row.isHidden, now: now()))
    case .pending:
      let ttl = AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
      return now() - row.createdAt <= ttl ? AdvertiseAttrs.of(.connection) : nil
    case .closed:
      return nil
    }
  }

  /// The row of `type` on which `did` is our own participant, the ACTIVE one first. The query
  /// matches the DID anywhere in the serialized participants, display names included, so each
  /// candidate is confirmed on the participant marked as us.
  private func ownRow(_ did: String, type: ConversationType) async throws -> Conversation? {
    let rows = try await conversationStore.findAnyConversationCandidates(did)
      .map { ConversationMapper.toDomainModel($0) }
      .filter { row in
        row.type == type
          && row.participants.contains {
            $0.isCurrentUser && $0.userId.utf8.elementsEqual(did.utf8)
          }
      }
    return rows.first { $0.status == .active } ?? rows.first
  }
}
