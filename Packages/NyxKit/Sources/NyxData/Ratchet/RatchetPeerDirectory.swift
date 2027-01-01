import NyxDomain
import NyxPersistence
import NyxProtocol

/// What the ratchet layer asks of the rest of the app about who a DID of ours talks to: nyx-android's
/// `RatchetPeerDirectory`.
///
/// It answers from the conversation and group tables, which a backup carries and the ratchet tables
/// do not, so a restored device knows its peers before it has a single session.
public protocol RatchetPeerDirectory: Sendable {
  /// Whether `peerDid` is a peer of our `ourDid`: the other participant of a direct or whistle
  /// conversation held under `ourDid`, or a member (not one who left) of a group whose group DID
  /// of ours is `ourDid`. The test an `init` has to pass.
  func isKnownPeer(ourDid: String, peerDid: String) async throws -> Bool

  /// Whether `did` is a group DID of ours, the only kind whose peers a roster can still name later.
  func isOurGroupDid(_ did: String) async throws -> Bool

  /// Whether `did` already belongs to a conversation or group of this device, as a participant or a
  /// member: what a device DID of a peer's list may not be.
  func usesDid(_ did: String) async throws -> Bool

  /// Every (our DID, peer DID) of an ACTIVE direct chat and every (our group DID, member group DID)
  /// of a group we are in. Whistles are not listed: their rows are never backed up. What a restore
  /// sends an `init` to, each with the time the pair began: the member's `added_at`, or the time of
  /// the direct chat's oldest message, its last activity when it
  /// has none, and 0 for a chat with a lifetime (old by construction).
  func allPeers() async throws -> [RatchetPairAge]

  /// The time of the newest message the archive this device was restored from held (epoch ms),
  /// `0` when it held none, and nil on a device that never restored: the `have_until` of a restore.
  func haveUntil() async throws -> Int64?

  /// The ACTIVE direct chat of `ourDid` whose contact was at `formerDid` before its last move, or
  /// nil.
  func movedFrom(ourDid: String, formerDid: String) async throws -> MovedPeer?

  /// Whether something other than the conversation `conversationId` holds `did`: another chat, as a
  /// participant or a former DID, or a group member.
  func isTaken(_ did: String, besides conversationId: String) async throws -> Bool

  /// The contact of `moved` is at `formerDid` again: its messages, its devices and the participant
  /// follow, and the former DID is forgotten.
  func moveBack(_ moved: MovedPeer, to formerDid: String) async throws

  /// The contact that has just moved away from `formerDid` had sent an `init` from it at `at`
  /// (epoch ms): the move counts as no earlier than that.
  func movedAfterInit(formerDid: String, at: Int64) async throws

  /// `peerDid` restored their device and our `ourDid` has taken the key it pinned now: the chat
  /// with them says so in a neutral line, and its verified flag is cleared, since the key that was
  /// verified is not the one in use.
  func peerRestoredDevice(ourDid: String, peerDid: String, at: Int64) async throws

  /// A frame of `peerDid` to `ourDid` opened, the first since `previousAt`, after a silence longer
  /// than the mediator keeps a frame. Runs in the transaction that took the frame.
  func peerIsBack(ourDid: String, peerDid: String, previousAt: Int64) async throws

  /// Whether our group DID `ourDid` records `peerDid` as its group's admin: what a frame to them
  /// then says (`adm`).
  func recordsAsAdmin(ourDid: String, peerDid: String) async throws -> Bool

  /// `peerDid` said in a frame to `ourDid` that it records `ourDid` as its group's admin. Runs in
  /// the transaction that took the frame.
  func namesUsAdmin(ourDid: String, peerDid: String) async throws
}

/// The direct chat `conversationId` whose contact is at `peerDid` now and moved away from another
/// DID at `until` (epoch ms).
public struct MovedPeer: Sendable, Hashable {
  public let conversationId: String
  public let peerDid: String
  public let until: Int64
}

/// A pair and the time (epoch ms) it began.
public struct RatchetPairAge: Sendable, Hashable {
  public let pair: RatchetPair
  public let since: Int64

  public init(pair: RatchetPair, since: Int64) {
    self.pair = pair
    self.since = since
  }
}

/// `RatchetPeerDirectory` over the conversation and group stores and the restored history.
public struct StoreRatchetPeerDirectory: RatchetPeerDirectory {
  private let conversationStore: ConversationStore
  private let groupMemberStore: GroupMemberStore
  private let groupInviteStore: GroupInviteStore
  private let messageStore: MessageStore
  private let contactStore: ContactStore
  private let deviceStore: DeviceStore
  private let history: any RestoredHistory
  private let devices: DeviceDirectory
  private let groupCatchUp: GroupCatchUp?

  public init(
    conversationStore: ConversationStore, groupMemberStore: GroupMemberStore,
    groupInviteStore: GroupInviteStore,
    messageStore: MessageStore, contactStore: ContactStore, deviceStore: DeviceStore,
    history: any RestoredHistory, devices: DeviceDirectory,
    groupCatchUp: GroupCatchUp? = nil
  ) {
    self.conversationStore = conversationStore
    self.groupMemberStore = groupMemberStore
    self.groupInviteStore = groupInviteStore
    self.messageStore = messageStore
    self.contactStore = contactStore
    self.deviceStore = deviceStore
    self.history = history
    self.devices = devices
    self.groupCatchUp = groupCatchUp
  }

  /// A DID of ours or of a peer is asked about by its device DID too: both are taken back to the
  /// root the chat is held under.
  public func isKnownPeer(ourDid deviceOurDid: String, peerDid devicePeerDid: String)
    async throws -> Bool
  {
    // The link pair of another device of ours is a pair like any other: it is how `sync` travels
    if try await devices.isLinkPair(ourDid: deviceOurDid, peerDid: devicePeerDid) { return true }
    let ourDid = try await devices.rootOf(deviceOurDid)
    let peerDid = try await devices.rootOf(devicePeerDid)
    // Two DIDs of one account: the mailboxes two of our devices share at Maximum. The main device
    // has no device row, so its own root pairs with itself once it holds its signed list
    if ourDid == peerDid {
      if deviceOurDid != devicePeerDid { return true }
      if try await devices.isOwnRoot(ourDid) { return true }
    }
    for record in try await conversationStore.findAnyConversationCandidates(peerDid) {
      let conversation = ConversationMapper.toDomainModel(record)
      guard conversation.type != .group else { continue }
      let participants = conversation.participants
      if participants.contains(where: { $0.isCurrentUser && $0.userId == ourDid })
        && participants.contains(where: { !$0.isCurrentUser && $0.userId == peerDid })
      {
        return true
      }
    }
    let rows = try await groupMemberStore.findAllRowsByGroupDid(peerDid)
    guard let member = rows.first(where: { $0.leftAt == nil && !$0.isSelf }) else { return false }
    return try await groupMemberStore.getOurGroupDid(groupId: member.groupId) == ourDid
  }

  /// The ACTIVE direct chat or group in which `ourDid` and the root `peerDid` talk, or nil when
  /// there is none.
  public func conversationOf(ourDid: String, peerDid: String) async throws -> String? {
    let ourRoot = try await devices.rootOf(ourDid)
    for record in try await conversationStore.findAnyConversationCandidates(peerDid) {
      let conversation = ConversationMapper.toDomainModel(record)
      // Never a chat with an organisation: nothing of a whistle reaches another device of ours
      guard conversation.type == .direct, conversation.status == .active else { continue }
      let participants = conversation.participants
      if participants.contains(where: { $0.isCurrentUser && $0.userId == ourRoot })
        && participants.contains(where: { !$0.isCurrentUser && $0.userId == peerDid })
      {
        return record.id
      }
    }
    for row in try await groupMemberStore.findAllRowsByGroupDid(peerDid)
    where row.leftAt == nil && !row.isSelf {
      if try await groupMemberStore.getOurGroupDid(groupId: row.groupId) == ourRoot {
        return row.groupId
      }
    }
    return nil
  }

  public func isOurGroupDid(_ did: String) async throws -> Bool {
    let root = try await devices.rootOf(did)
    return try await groupMemberStore.getAllOurGroupDids().contains(root)
  }

  public func usesDid(_ did: String) async throws -> Bool {
    if try await !conversationStore.findAnyConversationCandidates(did).isEmpty { return true }
    return try await !groupMemberStore.findAllRowsByGroupDid(did).isEmpty
  }

  public func allPeers() async throws -> [RatchetPairAge] {
    var peers: [RatchetPairAge] = []
    var seen: Set<RatchetPair> = []
    func add(_ pair: RatchetPair, since: Int64) {
      if seen.insert(pair).inserted { peers.append(RatchetPairAge(pair: pair, since: since)) }
    }
    for record in try await conversationStore.getConversationsByType(
      ConversationType.direct.rawValue)
    {
      let conversation = ConversationMapper.toDomainModel(record)
      guard conversation.status == .active,
        let own = conversation.participants.first(where: { $0.isCurrentUser })?.userId,
        let other = conversation.participants.first(where: { !$0.isCurrentUser })?.userId
      else { continue }
      // A chat whose messages disappear keeps only young ones: its oldest says nothing of its age
      var since: Int64 = 0
      if record.disappearSecs <= 0 {
        since =
          try await messageStore.oldestMessageTime(conversationId: record.id) ?? record.timestamp
      }
      add(RatchetPair(ourDid: own, peerDid: other), since: since)
    }
    for groupId in try await groupMemberStore.getOurGroups() {
      guard let own = try await groupMemberStore.getOurGroupDid(groupId: groupId) else { continue }
      for member in try await groupMemberStore.getMembersForGroupSnapshot(groupId: groupId)
      where !member.isSelf {
        add(RatchetPair(ourDid: own, peerDid: member.groupDid), since: member.addedAt)
      }
    }
    return peers
  }

  public func haveUntil() async throws -> Int64? {
    try history.get()
  }

  /// Our main device answers for all of ours: it makes the removals, and a linked device may have
  /// missed one.
  public func peerIsBack(ourDid: String, peerDid: String, previousAt: Int64) async throws {
    guard try await devices.isMain() else { return }
    try await groupCatchUp?.heard(
      ourDid: ourDid, memberDid: try await devices.rootOf(peerDid), previousAt: previousAt)
  }

  public func recordsAsAdmin(ourDid: String, peerDid: String) async throws -> Bool {
    try await groupMemberStore.recordsAsAdmin(ourDid: ourDid, did: peerDid)
  }

  /// Both DIDs as they came: only a frame from a member's own group DID marks them, not one of a
  /// linked device of theirs. Our main device answers for the account, as when somebody is back.
  public func namesUsAdmin(ourDid: String, peerDid: String) async throws {
    guard try await groupMemberStore.markKnowsUsAdmin(ourDid: ourDid, did: peerDid) == 1,
      try await devices.isMain()
    else { return }
    try await groupCatchUp?.marked(ourDid: ourDid, memberDid: peerDid)
  }

  public func movedFrom(ourDid: String, formerDid: String) async throws -> MovedPeer? {
    let ourRoot = try await devices.rootOf(ourDid)
    for record in try await conversationStore.findAnyConversationCandidates(formerDid) {
      let conversation = ConversationMapper.toDomainModel(record)
      guard conversation.type == .direct, conversation.status == .active,
        conversation.participants.contains(where: { $0.isCurrentUser && $0.userId == ourRoot }),
        let peer = conversation.participants.first(where: {
          !$0.isCurrentUser && $0.formerDid == formerDid
        }), let until = peer.formerUntil
      else { continue }
      return MovedPeer(conversationId: record.id, peerDid: peer.userId, until: until)
    }
    return nil
  }

  public func isTaken(_ did: String, besides conversationId: String) async throws -> Bool {
    let chats = try await conversationStore.findAnyConversationCandidates(did)
    if chats.contains(where: {
      $0.id != conversationId && ConversationMapper.claimsDid($0, did)
    }) {
      return true
    }
    return try await !groupMemberStore.findAllRowsByGroupDid(did).isEmpty
  }

  public func moveBack(_ moved: MovedPeer, to formerDid: String) async throws {
    guard
      let record = try await conversationStore.getConversationById(moved.conversationId)
    else { return }
    let participants = ConversationMapper.toDomainModel(record).participants.map { participant in
      var participant = participant
      if !participant.isCurrentUser {
        participant.userId = formerDid
        participant.formerDid = nil
        participant.formerUntil = nil
      }
      return participant
    }
    try await messageStore.rebindSender(
      conversationId: record.id, from: moved.peerDid, to: formerDid)
    if var contact = try await contactStore.getContactById(record.id) {
      contact.did = formerDid
      try await contactStore.updateContact(contact)
    }
    try await groupInviteStore.repointPairwise(from: moved.peerDid, to: formerDid)
    try await conversationStore.updateParticipants(
      conversationId: record.id,
      participants: ConversationMapper.serializeParticipants(participants))
    try await deviceStore.moveRoot(from: moved.peerDid, to: formerDid)
  }

  public func movedAfterInit(formerDid: String, at: Int64) async throws {
    for record in try await conversationStore.findAnyConversationCandidates(formerDid) {
      let participants = ConversationMapper.toDomainModel(record).participants
      let later = participants.map { participant in
        var participant = participant
        if participant.formerDid == formerDid {
          participant.formerUntil = max(participant.formerUntil ?? 0, at)
        }
        return participant
      }
      guard later != participants else { continue }
      try await conversationStore.updateParticipants(
        conversationId: record.id, participants: ConversationMapper.serializeParticipants(later))
    }
  }

  public func peerRestoredDevice(
    ourDid deviceOurDid: String, peerDid: String, at: Int64
  ) async throws {
    let ourDid = try await devices.rootOf(deviceOurDid)
    var chats: [String] = []
    for record in try await conversationStore.findAnyConversationCandidates(peerDid) {
      let conversation = ConversationMapper.toDomainModel(record)
      guard conversation.type != .group else { continue }
      let participants = conversation.participants
      if participants.contains(where: { $0.isCurrentUser && $0.userId == ourDid })
        && participants.contains(where: { !$0.isCurrentUser && $0.userId == peerDid })
      {
        chats.append(record.id)
      }
    }
    for row in try await groupMemberStore.findAllRowsByGroupDid(peerDid)
    where row.leftAt == nil && !row.isSelf {
      if try await groupMemberStore.getOurGroupDid(groupId: row.groupId) == ourDid {
        chats.append(row.groupId)
      }
    }
    for chat in chats {
      _ = try await conversationStore.clearVerified(conversationId: chat)
      try await messageStore.insertNewMessage(
        MessageControlOps.systemLine(
          conversationId: chat, content: SystemLineCodec.restoredContent(did: peerDid), at: at))
    }
  }
}
