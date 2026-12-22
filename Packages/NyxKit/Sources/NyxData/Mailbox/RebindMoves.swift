import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

extension MessageStore {
  /// Files what `from` sent in `conversationId`, its tombstones, reactions and quotes under `to`:
  /// the DID moved.
  func rebindSender(conversationId: String, from: String, to: String) async throws {
    _ = try await reassignWireSender(conversationId: conversationId, from: from, to: to)
    try await reassignTombstoneSender(conversationId: conversationId, from: from, to: to)
    _ = try await reassignReactor(
      conversationId: conversationId, fromReactorDids: [from], toReactorDid: to)
    for row in try await getQuotingRowsOf(conversationId: conversationId) {
      guard var quote = ReplyToCodec.decode(row.replyQuote),
        KotlinText.equals(quote.senderId, from)
      else { continue }
      quote.senderId = to
      _ = try await updateReplyQuote(messageId: row.id, quote: ReplyToCodec.encode(quote))
    }
  }
}

/// Rewrites the participants of the group `groupId` from its current members, keeping the roles the
/// conversation holds; the role of `old` follows the member to `new`.
func rebuildGroupParticipants(
  conversationStore: ConversationStore, groupMemberStore: GroupMemberStore, groupId: String,
  from old: String, to new: String
) async throws {
  guard let record = try await conversationStore.getConversationById(groupId) else { return }
  var conversation = ConversationMapper.toDomainModel(record)
  var roles: [String: ParticipantRole] = [:]
  for participant in conversation.participants {
    roles[participant.userId == old ? new : participant.userId] = participant.role
  }
  conversation.participants = try await groupMemberStore.getMembersForGroupSnapshot(
    groupId: groupId
  ).map { member in
    Participant(
      userId: member.groupDid, displayName: member.displayName, avatarUrl: nil,
      role: roles[member.groupDid] ?? .member, joinedAt: member.addedAt,
      isCurrentUser: member.isSelf)
  }
  try await conversationStore.updateConversation(ConversationMapper.toEntity(conversation))
}
