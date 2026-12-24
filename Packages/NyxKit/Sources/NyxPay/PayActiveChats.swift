import Foundation
import NyxFoundation
import NyxPersistence

/// A chat or a group as the catch-up of its marks sees it: our DID in it, and the DIDs this device
/// has written to from that one.
struct PayActiveChat: Sendable, Equatable {
  let own: String
  let peers: [String]
}

/// The chats and groups that marks are kept on, read from the chat tables and never from the marks:
/// a restored backup and a new month have no marks to read.
public struct PayActiveChats: Sendable {
  private let conversations: ConversationStore
  private let messages: MessageStore
  private let members: GroupMemberStore
  private let devices: DeviceStore
  private let nowMillis: @Sendable () -> Int64

  public init(
    conversations: ConversationStore, messages: MessageStore, members: GroupMemberStore,
    devices: DeviceStore,
    nowMillis: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.conversations = conversations
    self.messages = messages
    self.members = members
    self.devices = devices
    self.nowMillis = nowMillis
  }

  /// Those with traffic since `millis`, the most recent first, no blocked contact and no group that
  /// was left; and a code this person scanned that may still be accepted, with no peer: the accept
  /// comes to `own`. The peers are only those the mediator has already
  /// seen this device write to from `own`, so a `fund` frame made of them tells it nothing new.
  func since(_ millis: Int64) async throws -> [PayActiveChat] {
    let linked = try await devices.ownDevices().contains(where: \.main)
    var chats: [PayActiveChat] = []
    for row in try await conversations.getActiveConversations(
      since: millis,
      askedSince: nowMillis() - AppConstants.Invite.pendingRequestTTL.wholeMilliseconds)
    {
      guard let own = try await ownDid(row) else { continue }
      if linked {
        // A linked device is written to on a DID of its own; the one the chat names is the main
        // device's to pay for
        if let mine = try await devices.thisDevice(root: own) {
          chats.append(PayActiveChat(own: mine, peers: []))
        }
        continue
      }
      var peers: [String] = []
      if row.status == "ACTIVE",
        let wrote = try await messages.lastSent(
          conversationId: row.id, from: own, since: millis)
      {
        peers = try await self.peers(row, wrote: wrote)
      }
      chats.append(PayActiveChat(own: own, peers: peers))
    }
    return chats
  }

  private func ownDid(_ row: ConversationRecord) async throws -> String? {
    if row.type == "GROUP" {
      guard let me = try await members.getSelfMember(groupId: row.id), me.leftAt == nil else {
        return nil
      }
      return me.groupDid
    }
    return ConversationMapper.toDomainModel(row).participants.first(where: \.isCurrentUser)?.userId
  }

  /// A member who joined after `wrote`, our last message, has had nothing from us yet.
  private func peers(_ row: ConversationRecord, wrote: Int64) async throws -> [String] {
    if row.type == "GROUP" {
      return try await members.getMembersForGroupSnapshot(groupId: row.id)
        .filter { !$0.isSelf && $0.addedAt <= wrote }.map(\.groupDid)
    }
    return ConversationMapper.toDomainModel(row).participants.filter { !$0.isCurrentUser }
      .map(\.userId)
  }
}
