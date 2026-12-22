extension MessageRepository {
  /// The conversation a frame from the sender DID `from` belongs in: the pairwise lookup first (a
  /// direct peer, or an organisation's thread DID once the accept has bound it), then the group
  /// member table, which never resolves our own group DID and where a group DID appears before the
  /// roster is known. Group conversation ids and protocol group ids are the same value, so the
  /// group id points straight at the conversation.
  ///
  /// A whistle that has not been accepted yet resolves to nothing, because the pairwise lookup
  /// excludes `PENDING` whistles, which is what keeps the organisation's shared opener DID from
  /// confirming a message on a thread it does not own. The thread DID resolves once the accept has
  /// rebound the organisation participant to it.
  func conversation(ofSender from: String, groups: any GroupRepository) async throws
    -> Conversation?
  {
    if let direct = try await findConversationByParticipantDid(from) {
      return direct
    }
    guard let groupId = try await groups.findGroupIdByMemberDid(from) else { return nil }
    return try await getConversationById(groupId)
  }
}

extension GroupRepository {
  /// The DID this device speaks as inside `conversation`; in a group, the member table says. A
  /// frame never resolves to the note to self, whose participant is no DID.
  func ourDid(in conversation: Conversation) async throws -> String? {
    switch conversation.type {
    case .group: try await getOurGroupDid(groupId: conversation.id)
    case .direct, .whistle: conversation.participants.first(where: \.isCurrentUser)?.userId
    case .noteToSelf: nil
    }
  }
}
