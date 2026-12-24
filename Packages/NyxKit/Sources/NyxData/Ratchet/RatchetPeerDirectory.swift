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

  /// `peerDid` restored their device and our `ourDid` has taken the key it pinned now: the chat
  /// with them says so in a neutral line, and its verified flag is cleared, since the key that was
  /// verified is not the one in use.
  func peerRestoredDevice(ourDid: String, peerDid: String, at: Int64) async throws

  /// A frame of `peerDid` to `ourDid` opened, the first since `previousAt`, after a silence longer
  /// than the mediator keeps a frame. Runs in the transaction that took the frame.
  func peerIsBack(ourDid: String, peerDid: String, previousAt: Int64) async throws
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
  private let messageStore: MessageStore
  private let history: any RestoredHistory
  private let devices: DeviceDirectory
  private let groupCatchUp: GroupCatchUp?

  public init(
    conversationStore: ConversationStore, groupMemberStore: GroupMemberStore,
    messageStore: MessageStore, history: any RestoredHistory, devices: DeviceDirectory,
    groupCatchUp: GroupCatchUp? = nil
  ) {
    self.conversationStore = conversationStore
    self.groupMemberStore = groupMemberStore
    self.messageStore = messageStore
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

  public func peerRestoredDevice(ourDid: String, peerDid: String, at: Int64) async throws {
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
