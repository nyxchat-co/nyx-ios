import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// `MessageControlRepository` over the message and conversation stores: nyx-android's
/// `MessageControlRepositoryImpl`. Every method is one transaction. The writes themselves are
/// `MessageControlOps`, shared with the transactions that store a message and apply what waited
/// for it.
///
/// A frame whose target is stored is applied if the target is in the frame's conversation. One
/// whose target is not stored is dropped when a tombstone names it (the message was deleted or
/// expired here, and stays gone) and parked otherwise.
public final class MessageControlRepositoryImpl: MessageControlRepository {
  private let messageStore: MessageStore
  private let conversationStore: ConversationStore
  private let groupPendingFrameStore: GroupPendingFrameStore
  private let contactStore: ContactStore
  private let groupMemberStore: GroupMemberStore
  private let transaction: any DatabaseTransactionRunner
  private let clock: any NyxClock

  public init(
    messageStore: MessageStore, conversationStore: ConversationStore,
    groupPendingFrameStore: GroupPendingFrameStore, contactStore: ContactStore,
    groupMemberStore: GroupMemberStore,
    transaction: any DatabaseTransactionRunner, clock: any NyxClock = SystemClock()
  ) {
    self.messageStore = messageStore
    self.conversationStore = conversationStore
    self.groupPendingFrameStore = groupPendingFrameStore
    self.contactStore = contactStore
    self.groupMemberStore = groupMemberStore
    self.transaction = transaction
    self.clock = clock
  }

  public func applyChatTimer(
    conversationId: String, byDid: String, timer: ChatTimer, receivedAt: Int64
  ) async throws -> Bool {
    try await transaction { [self] in
      try await MessageControlOps.adoptTimer(
        messageStore: messageStore, conversationStore: conversationStore,
        conversationId: conversationId, timer: timer, byDid: byDid, lineAt: receivedAt)
    }
  }

  public func applyParked() async throws {
    try await transaction { [self] in
      let now = clock.currentTimeMillis
      for stored in try await messageStore.getMessagesWithPendingOps() {
        try await MessageControlOps.applyParked(
          messageStore: messageStore, stored: stored, now: now)
      }
    }
  }

  public func applyPeerName(
    conversationId: String, peerDid: String, name: ProfileName, receivedAt: Int64
  ) async throws -> Bool {
    try await transaction { [self] in
      guard let conversation = try await conversationStore.getConversationById(conversationId),
        KotlinText.equals(conversation.type, ConversationType.direct.rawValue),
        let was = ConversationMapper.toDomainModel(conversation).participants.first(where: {
          KotlinText.equals($0.userId, peerDid) && !$0.isCurrentUser
        })?.displayName,
        replaces(name.rev, conversation.nameRev)
      else { return false }

      try await conversationStore.setNameRev(conversationId: conversationId, rev: name.rev)
      try await contactStore.setDisplayNameByDid(peerDid, displayName: name.value)
      if !KotlinText.equals(was, name.value) {
        try await MessageControlOps.renameParticipant(
          conversationStore: conversationStore, conversation: conversation, did: peerDid,
          name: name.value)
        try await messageStore.insertNewMessage(
          MessageControlOps.systemLine(
            conversationId: conversationId,
            content: SystemLineCodec.nameContent(did: peerDid, was: was, now: name.value),
            at: receivedAt))
      }
      return true
    }
  }

  public func applyMemberName(groupId: String, memberDid: String, name: ProfileName) async throws
    -> Bool
  {
    try await transaction { [self] in
      guard
        let member = try await groupMemberStore.getMember(groupId: groupId, groupDid: memberDid),
        !member.isSelf, member.leftAt == nil,
        replaces(name.rev, member.nameRev)
      else { return false }

      try await groupMemberStore.setMemberName(
        groupId: groupId, groupDid: memberDid, displayName: name.value, rev: name.rev)
      if let conversation = try await conversationStore.getConversationById(groupId) {
        try await MessageControlOps.renameParticipant(
          conversationStore: conversationStore, conversation: conversation, did: memberDid,
          name: name.value)
      }
      return true
    }
  }

  public func applyGroupName(
    groupId: String, byDid: String, name: ProfileName, receivedAt: Int64
  ) async throws -> Bool {
    try await transaction { [self] in
      guard let conversation = try await conversationStore.getConversationById(groupId),
        KotlinText.equals(conversation.type, ConversationType.group.rawValue),
        let admin = try await groupMemberStore.getAdminDid(groupId: groupId),
        KotlinText.equals(admin, byDid), replaces(name.rev, conversation.nameRev)
      else { return false }

      try await conversationStore.setGroupName(
        conversationId: groupId, name: name.value, rev: name.rev)
      if conversation.displayName.map({ !KotlinText.equals($0, name.value) }) ?? true {
        try await messageStore.insertNewMessage(
          MessageControlOps.systemLine(
            conversationId: groupId,
            content: SystemLineCodec.groupNameContent(byDid: byDid, now: name.value),
            at: receivedAt))
      }
      return true
    }
  }

  public func hasGroupCreator(groupId: String) async throws -> Bool {
    try await groupMemberStore.getAdminDid(groupId: groupId) != nil
  }

  public func applyPeerAvatar(conversationId: String, peerDid: String, avatar: ProfileAvatar)
    async throws -> Bool
  {
    try await transaction { [self] in
      guard let conversation = try await conversationStore.getConversationById(conversationId),
        KotlinText.equals(conversation.type, ConversationType.direct.rawValue),
        ConversationMapper.toDomainModel(conversation).participants.contains(where: {
          KotlinText.equals($0.userId, peerDid) && !$0.isCurrentUser
        }),
        replaces(avatar.rev, conversation.avatarRev)
      else { return false }

      try await conversationStore.setAvatar(
        conversationId: conversationId, jpeg: avatar.jpeg.map { Data($0) }, rev: avatar.rev)
      return true
    }
  }

  public func applyGroupAvatar(
    groupId: String, byDid: String, avatar: ProfileAvatar, receivedAt: Int64
  ) async throws -> Bool {
    try await transaction { [self] in
      guard let conversation = try await conversationStore.getConversationById(groupId),
        KotlinText.equals(conversation.type, ConversationType.group.rawValue),
        let admin = try await groupMemberStore.getAdminDid(groupId: groupId),
        KotlinText.equals(admin, byDid), replaces(avatar.rev, conversation.avatarRev)
      else { return false }

      try await conversationStore.setAvatar(
        conversationId: groupId, jpeg: avatar.jpeg.map { Data($0) }, rev: avatar.rev)
      try await messageStore.insertNewMessage(
        MessageControlOps.systemLine(
          conversationId: groupId,
          content: SystemLineCodec.groupPictureContent(byDid: byDid), at: receivedAt))
      return true
    }
  }

  public func applyReaction(
    conversationId: String, reactorDid: String, body: ReactionBody, payload: String
  ) async throws -> ControlOutcome {
    try await transaction { [self] in
      let now = clock.currentTimeMillis
      guard
        let target = try await messageStore.findBySenderAndWireId(
          senderDid: body.targetSender, wireId: body.targetId)
      else {
        return try await parkUnlessTombstoned(
          conversationId: conversationId, targetSenderDid: body.targetSender,
          targetWireId: body.targetId, kind: .reaction, actorDid: reactorDid, payload: payload,
          at: body.at, now: now)
      }
      if !KotlinText.equals(target.conversationId, conversationId) { return .ignored }
      let applied = try await MessageControlOps.applyReaction(
        messageStore: messageStore, target: target, reactorDid: reactorDid, emoji: body.emoji,
        at: body.at)
      return applied ? .applied : .ignored
    }
  }

  public func applyPin(
    conversationId: String, actorDid: String, body: PinBody, payload: String
  ) async throws -> ControlOutcome {
    try await transaction { [self] in
      let now = clock.currentTimeMillis
      guard
        let target = try await messageStore.findBySenderAndWireId(
          senderDid: body.targetSender, wireId: body.targetId)
      else {
        return try await parkUnlessTombstoned(
          conversationId: conversationId, targetSenderDid: body.targetSender,
          targetWireId: body.targetId, kind: .pin, actorDid: actorDid, payload: payload,
          at: body.at, now: now)
      }
      if !KotlinText.equals(target.conversationId, conversationId) { return .ignored }
      let applied = try await MessageControlOps.applyPin(
        messageStore: messageStore, target: target, actorDid: actorDid, until: body.until,
        at: body.at, now: now)
      return applied ? .applied : .ignored
    }
  }

  public func applyEdit(
    conversationId: String, authorDid: String, body: MessageEditBody, payload: String
  ) async throws -> ControlOutcome {
    try await transaction { [self] in
      let now = clock.currentTimeMillis
      guard
        let target = try await messageStore.findBySenderAndWireId(
          senderDid: authorDid, wireId: body.id)
      else {
        return try await parkUnlessTombstoned(
          conversationId: conversationId, targetSenderDid: authorDid, targetWireId: body.id,
          kind: .edit, actorDid: authorDid, payload: payload, at: body.at, now: now)
      }
      if !KotlinText.equals(target.conversationId, conversationId) { return .ignored }
      let applied = try await MessageControlOps.applyEdit(
        messageStore: messageStore, target: target, authorDid: authorDid, edit: body)
      return applied ? .applied : .ignored
    }
  }

  public func pruneExpired() async throws -> Int {
    try await transaction { [self] in
      let now = clock.currentTimeMillis
      let frames = try await groupPendingFrameStore.deleteOlderThan(
        cutoff: now - AppConstants.Group.pendingFrameMaxAgeMs)
      return try await messageStore.prunePendingOps(
        before: now - MessageControlOps.parkedRetentionMs)
        + messageStore.pruneTombstones(now: now) + frames
    }
  }

  /// Whether a peer's `rev` replaces the `stored` one; one past the ceiling of `Revisions` replaces
  /// nothing, and a stored one past it counts as none.
  private func replaces(_ rev: Int64, _ stored: Int64) -> Bool {
    let now = clock.currentTimeMillis
    return Revisions.isSound(rev, now: now)
      && ProfileCodec.supersedes(rev, Revisions.held(stored, now: now))
  }

  private func parkUnlessTombstoned(
    conversationId: String, targetSenderDid: String, targetWireId: String, kind: PendingOpKind,
    actorDid: String, payload: String, at: Int64, now: Int64
  ) async throws -> ControlOutcome {
    if try await messageStore.isTombstoned(
      senderDid: targetSenderDid, wireId: targetWireId, now: now)
    {
      return .ignored
    }
    let parked = try await MessageControlOps.park(
      messageStore: messageStore, conversationId: conversationId,
      targetSenderDid: targetSenderDid, targetWireId: targetWireId, kind: kind,
      actorDid: actorDid, payload: payload, at: at, now: now)
    return parked ? .parked : .ignored
  }
}
