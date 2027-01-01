import Foundation
import NyxDomain
import NyxPersistence

/// One of our roots: our DID in a direct chat or a group, the chat it belongs to and the peer roots
/// there.
public struct OwnRootChat: Sendable, Equatable, CustomStringConvertible {
  public let root: String
  public let conversationId: String
  public let peers: [String]
  public let lastActivity: Int64

  public init(root: String, conversationId: String, peers: [String], lastActivity: Int64) {
    self.root = root
    self.conversationId = conversationId
    self.peers = peers
    self.lastActivity = lastActivity
  }

  public var description: String { "OwnRootChat(peers=\(peers.count))" }
}

/// Our roots, as the chats name them (navia's `docs/protocol.md`, 7.6): what a device list is
/// signed for.
public struct OwnRoots: Sendable {
  private let conversations: ConversationStore
  private let groupMembers: GroupMemberStore

  public init(conversations: ConversationStore, groupMembers: GroupMemberStore) {
    self.conversations = conversations
    self.groupMembers = groupMembers
  }

  /// Every ACTIVE direct chat, in the order the store gives them.
  public func direct() async throws -> [OwnRootChat] {
    var chats: [OwnRootChat] = []
    for record in try await conversations.getActiveDirectConversations() {
      let participants = ConversationMapper.toDomainModel(record).participants
      guard let own = participants.first(where: \.isCurrentUser)?.userId,
        let peer = participants.first(where: { !$0.isCurrentUser })?.userId
      else { continue }
      chats.append(
        OwnRootChat(
          root: own, conversationId: record.id, peers: [peer], lastActivity: record.timestamp))
    }
    return chats
  }

  /// The direct chats that wait for the other person's answer.
  public func waiting() async throws -> [OwnRootChat] {
    var chats: [OwnRootChat] = []
    for record in try await conversations.getConversationsByType(ConversationType.direct.rawValue)
    where record.status == ConversationStatus.pending.rawValue && !record.isHidden {
      let participants = ConversationMapper.toDomainModel(record).participants
      guard let own = participants.first(where: \.isCurrentUser)?.userId,
        let peer = participants.first(where: { !$0.isCurrentUser })?.userId
      else { continue }
      chats.append(
        OwnRootChat(
          root: own, conversationId: record.id, peers: [peer], lastActivity: record.timestamp))
    }
    return chats
  }

  /// Every ACTIVE direct chat and every group we are in, the most recently active first.
  public func all() async throws -> [OwnRootChat] {
    var chats = try await direct()
    for groupId in try await groupMembers.getOurGroups() {
      guard let own = try await groupMembers.getOurGroupDid(groupId: groupId),
        let chat = try await conversations.getConversationById(groupId)
      else { continue }
      chats.append(
        OwnRootChat(
          root: own, conversationId: groupId,
          peers: try await groupMembers.getOtherMemberDids(groupId: groupId),
          lastActivity: chat.timestamp))
    }
    return chats.sorted { $0.lastActivity > $1.lastActivity }
  }

  /// Our root in the chat `conversationId`, a direct chat or a group, or nil when there is none.
  public func rootOfConversation(_ conversationId: String) async throws -> String? {
    guard let record = try await conversations.getConversationById(conversationId) else {
      return nil
    }
    if record.type == ConversationType.group.rawValue {
      return try await groupMembers.getOurGroupDid(groupId: conversationId)
    }
    guard record.type == ConversationType.direct.rawValue else { return nil }
    return ConversationMapper.toDomainModel(record).participants.first(where: \.isCurrentUser)?
      .userId
  }

  /// The chat our root `root` belongs to, or nil when no ACTIVE direct chat and no group has it.
  public func of(_ root: String) async throws -> OwnRootChat? {
    for record in try await conversations.findAnyConversationCandidates(root)
    where record.type == ConversationType.direct.rawValue
      && record.status == ConversationStatus.active.rawValue
    {
      let participants = ConversationMapper.toDomainModel(record).participants
      guard participants.contains(where: { $0.isCurrentUser && $0.userId == root }),
        let peer = participants.first(where: { !$0.isCurrentUser })?.userId
      else { continue }
      return OwnRootChat(
        root: root, conversationId: record.id, peers: [peer], lastActivity: record.timestamp)
    }
    guard let member = try await groupMembers.findAllRowsByGroupDid(root).first(where: \.isSelf),
      let chat = try await conversations.getConversationById(member.groupId)
    else { return nil }
    return OwnRootChat(
      root: root, conversationId: member.groupId,
      peers: try await groupMembers.getOtherMemberDids(groupId: member.groupId),
      lastActivity: chat.timestamp)
  }
}
