import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence

/// What a linked device does when the main device sends the list of a new root (`sync lists` after
/// a `did-rebind`, navia's `docs/protocol.md`, 7.6): the device DIDs follow the new root, the list of
/// the old root is retired, and a direct chat or a group names the new root as ours. It is the
/// local half of what the main device does when its move is confirmed: it sends nothing and moves
/// no pay marks. nyx-android's `LinkedRootMove`.
public struct LinkedRootMove: LinkedRootMover {
  private let store: DeviceStore
  private let conversations: ConversationStore
  private let messages: MessageStore
  private let groupMembers: GroupMemberStore
  private let transaction: any DatabaseTransactionRunner
  private let rosterLock: AsyncLock
  /// Looks again for a group's admin: a leave may have named the DID we have just moved to.
  private let settleAdmin: @Sendable (_ groupId: String) async -> Void
  private let clock: any NyxClock

  public init(
    store: DeviceStore, conversations: ConversationStore, messages: MessageStore,
    groupMembers: GroupMemberStore, transaction: any DatabaseTransactionRunner,
    rosterLock: AsyncLock, settleAdmin: @escaping @Sendable (String) async -> Void,
    clock: any NyxClock = SystemClock()
  ) {
    self.store = store
    self.conversations = conversations
    self.messages = messages
    self.groupMembers = groupMembers
    self.transaction = transaction
    self.rosterLock = rosterLock
    self.settleAdmin = settleAdmin
    self.clock = clock
  }

  /// Moves the root `old` to `new` on this device.
  public func move(old: String, new: String) async throws {
    let groups = try await rosterLock.withLock {
      try await transaction { () async throws -> [String] in
        try await store.moveRoot(from: old, to: new)
        for record in try await conversations.findAnyConversationCandidates(old)
        where record.type == ConversationType.direct.rawValue {
          try await moveDirect(record, from: old, to: new)
        }
        var groups: [String] = []
        for row in try await groupMembers.findAllRowsByGroupDid(old) where row.isSelf {
          try await moveGroup(row.groupId, from: old, to: new)
          groups.append(row.groupId)
        }
        return groups
      }
    }
    // Outside the lock, which it takes itself
    for groupId in groups { await settleAdmin(groupId) }
  }

  private func moveDirect(_ record: ConversationRecord, from old: String, to new: String)
    async throws
  {
    let participants = ConversationMapper.toDomainModel(record).participants
    guard participants.contains(where: { $0.isCurrentUser && $0.userId == old }) else { return }
    let moved = participants.map { participant -> Participant in
      var participant = participant
      if participant.isCurrentUser { participant.userId = new }
      return participant
    }
    try await messages.rebindSender(conversationId: record.id, from: old, to: new)
    try await conversations.updateParticipants(
      conversationId: record.id, participants: ConversationMapper.serializeParticipants(moved))
  }

  /// A roster that already names the new DID has made a row of it: it is the same member as our own
  /// row, and is folded into it.
  private func moveGroup(_ groupId: String, from old: String, to new: String) async throws {
    if let named = try await groupMembers.getMember(groupId: groupId, groupDid: new), !named.isSelf
    {
      try await groupMembers.deleteMemberByDid(groupId: groupId, groupDid: new)
    }
    try await groupMembers.moveDid(
      groupId: groupId, from: old, to: new, at: clock.currentTimeMillis)
    try await messages.rebindSender(conversationId: groupId, from: old, to: new)
    try await groupMembers.reownRemoveOutbox(groupId: groupId, from: old, to: new)
    try await rebuildGroupParticipants(
      conversationStore: conversations, groupMemberStore: groupMembers, groupId: groupId,
      from: old, to: new)
  }
}
