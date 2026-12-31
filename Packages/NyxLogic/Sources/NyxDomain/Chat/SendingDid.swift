extension GroupRepository {
  /// Our DID in `conversation`, to send under: the group DID, or the one the user is the
  /// participant under, the note to self's too; nil when it has none.
  func sendingDid(in conversation: Conversation) async throws -> String? {
    switch conversation.type {
    case .group: try await getOurGroupDid(groupId: conversation.id)
    case .direct, .whistle, .noteToSelf:
      conversation.participants.first(where: \.isCurrentUser)?.userId
    }
  }
}
