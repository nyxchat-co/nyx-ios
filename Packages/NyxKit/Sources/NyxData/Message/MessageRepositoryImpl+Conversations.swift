import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// Conversations: create, find, delete, move and advertise their DIDs.
extension MessageRepositoryImpl {
  public func createConversation(_ conversation: Conversation) async throws -> Conversation {
    try await conversationStore.insertConversation(ConversationMapper.toEntity(conversation))
    return conversation
  }

  /// Looks for the note and creates it when there is none, in one transaction behind a lock, so
  /// two first opens cannot make two of them.
  public func getOrCreateNoteToSelf() async throws -> Conversation {
    let id = try await noteToSelfLock.withLock {
      try await transaction {
        if let existing = try await conversationStore.getNoteToSelf() { return existing.id }
        let created = UUID().uuidString.lowercased()
        try await conversationStore.insertConversationIfAbsent(
          ConversationMapper.toEntity(
            .noteToSelf(id: created, updatedAt: clock.currentTimeMillis)))
        return created
      }
    }
    guard let note = try await getConversationById(id) else { throw NoteToSelfMissingError() }
    return note
  }

  /// Re-advertises our DID in the conversation as it then stands, like
  /// `updateConversationStatusWithLock(conversationId:expectedStatus:newStatus:)`.
  public func updateConversationStatus(conversationId: String, status: ConversationStatus)
    async throws
  {
    try await conversationStore.updateStatus(
      conversationId: conversationId, status: status.rawValue)
    try await readvertiseOurDidIn(conversationId)
  }

  /// A status change that wins its compare-and-set asks for our DID in the conversation to be
  /// advertised again, as it is now: a scanner's or an inviter's `pending` direct row turning
  /// `active` moves its DID from class `connection` to `chat` (`docs/protocols/push.md`, "Advertise
  /// attributes and hints", the protocol).
  public func updateConversationStatusWithLock(
    conversationId: String, expectedStatus: ConversationStatus, newStatus: ConversationStatus
  ) async throws -> Bool {
    let rowsUpdated = try await conversationStore.updateStatusIfMatches(
      conversationId: conversationId, expectedStatus: expectedStatus.rawValue,
      newStatus: newStatus.rawValue)
    if rowsUpdated > 0 { try await readvertiseOurDidIn(conversationId) }
    return rowsUpdated > 0
  }

  public func getConversationById(_ conversationId: String) async throws -> Conversation? {
    guard let entity = try await conversationStore.getConversationById(conversationId) else {
      return nil
    }
    return try await withLastMessage(entity, nickname: conversationStore.nicknameOf(entity.id))
  }

  public func findConversationByParticipantDid(_ participantDid: String) async throws
    -> Conversation?
  {
    // Pairwise conversations only: DIRECT, plus an accepted WHISTLE, whose organisation
    // participant is by then a per-thread DID that behaves exactly like a pairwise one. The SQL
    // can only pattern match the serialized participant JSON, which also carries peer-supplied
    // display names, so every candidate is re-checked against `userId` exactly. A row that is not
    // PENDING wins: a PENDING DIRECT row left over for a peer whose other row went ACTIVE is
    // hidden, and filing the peer's messages in it would strand them there.
    let matching = try await conversationStore.findPeerConversationCandidates(participantDid)
      .filter { ConversationMapper.hasParticipant($0, participantDid) }
    let entity =
      matching.first { !KotlinText.equals($0.status, ConversationStatus.pending.rawValue) }
      ?? matching.first
    guard let entity else { return nil }
    return try await withLastMessage(entity, nickname: conversationStore.nicknameOf(entity.id))
  }

  /// The conversation `entity` holds, with its latest message, and its newest reaction when that
  /// is newer than the message. A removed reaction is no row of the query, so the preview falls back
  /// to the next newer one, or to the message. `nickname` is the one the user gave the contact.
  func withLastMessage(_ entity: ConversationRecord, nickname: String?) async throws
    -> Conversation
  {
    let lastMessage = try await messageStore.getLatestMessageForConversation(entity.id)
      .map { try MessageMapper.toDomainModel($0) }
    let lastReaction = try await messageStore.getLatestReaction(conversationId: entity.id)
      .flatMap { reaction in
        reaction.at > (lastMessage?.timestamp ?? 0)
          ? ConversationReaction(
            reactorDid: reaction.reactorDid, emoji: reaction.emoji, at: reaction.at) : nil
      }
    return ConversationMapper.toDomainModel(
      entity, lastMessage: lastMessage, lastReaction: lastReaction, nickname: nickname)
  }

  public func findPendingDirectConversations(peerDid: String) async throws -> [Conversation] {
    // A blank DID would turn the LIKE into '%%' and match every DIRECT row.
    if AndroidText.isBlank(peerDid) { return [] }

    // The SQL restricts to DIRECT and pattern matches the serialized participants, which also
    // carry display names and our own DID. So each candidate is confirmed on the deserialized
    // participants: the peer (the participant that is not us) must be `peerDid` exactly.
    // ConversationMapper.hasParticipant is not enough here, because it matches either side.
    return try await conversationStore.findDirectConversationCandidates(peerDid)
      .map { ConversationMapper.toDomainModel($0) }
      .filter { conversation in
        guard conversation.type == .direct, conversation.status == .pending,
          let peer = conversation.participants.first(where: { !$0.isCurrentUser })
        else { return false }
        return KotlinText.equals(peer.userId, peerDid)
      }
  }

  /// Removes a conversation and everything local that hangs off it.
  ///
  /// No leave or delete frame goes to the peers unless `forEveryone` queues a `chat-delete` for the
  /// one peer of an `active` direct chat. Leaving a group is its own operation with its own
  /// protocol message, so a group's members keep their copies of it. The mediator gets our
  /// DID's closing advertise on a connection that lists `push/1`, so the DID stops waking the
  /// device (`docs/protocols/push.md`, "Advertise attributes and hints").
  ///
  /// A group conversation's id is the protocol `group_id`, so the member, invite and roster outbox
  /// tables key off the same value and can be cleaned up here without going through the group
  /// repository. The outbox rows go in the same transaction: a deleted group keeps no member group
  /// DIDs at rest, and there is nobody left to send its roster for.
  ///
  /// The attachment files of its messages are deleted after the commit, once no row names them
  /// (`docs/protocols/attachments.md`, "On the device"); the orphan sweep at the next PIN catches
  /// any that a crash leaves. The picked sources of the items not yet encrypted are let go then
  /// too, so a camera recording's raw file goes with them.
  public func deleteConversation(_ conversationId: String, forEveryone: Bool) async throws {
    // One transaction for up to eight writes across eight tables. Without it a failure halfway
    // through strands group members whose conversation is gone, and every observing stream sees
    // each intermediate step as a real state.
    let deleted: DeletedConversation? = try await transaction {
      guard let entity = try await conversationStore.getConversationById(conversationId) else {
        return nil
      }
      let isGroup = KotlinText.equals(entity.type, ConversationType.group.rawValue)

      // Read before the rows that hold it go, for the closing advertise below
      let ourDid: String?
      if isGroup {
        ourDid = try await groupMemberStore.getOurGroupDid(groupId: conversationId)
      } else if KotlinText.equals(entity.type, ConversationType.noteToSelf.rawValue) {
        // A placeholder, not a DID: there is nothing to advertise a close for
        ourDid = nil
      } else {
        ourDid =
          ConversationMapper.toDomainModel(entity).participants.first(where: \.isCurrentUser)?
          .userId
      }

      // Read before the member rows go.
      let peerDids: [String]
      if isGroup {
        peerDids = try await groupMemberStore.getOtherMemberDids(groupId: conversationId)
      } else {
        peerDids = Self.peerDidOf(entity).map { [$0] } ?? []
      }
      let forgottenPeerDids = try await peerDidsListedNowhereElse(peerDids, conversationId)
      var chatDeleteQueued = false

      // The peer is asked to delete the chat too, from the DID it knows us by. The row keeps both
      // DIDs, because nothing of the conversation is left when the frame is sent.
      if forEveryone, KotlinText.equals(entity.type, ConversationType.direct.rawValue),
        KotlinText.equals(entity.status, ConversationStatus.active.rawValue)
      {
        if let ourDid, let peerDid = Self.peerDidOf(entity) {
          try await chatDeleteOutboxStore.enqueue(
            ChatDeleteOutboxRecord(
              ourDid: ourDid, peerDid: peerDid, queuedAt: clock.currentTimeMillis))
          chatDeleteQueued = true
        }
      }

      // Read before the attachment rows go with their messages, for deleting after the commit
      let attachmentFiles = try await outgoingAttachments.localFilesOf(conversationId)
      let pickedSources = try await outgoingAttachments.pickedSourcesOf(conversationId)

      // The `messages` foreign key already cascades. Deleting explicitly as well keeps the
      // behaviour from depending on whether foreign-key enforcement is on for this connection.
      try await messageStore.deleteMessagesForConversation(conversationId)

      // The contact is a projection of this conversation and is filed under its id. Leaving it
      // behind puts a row in the Contacts tab that opens a chat that is gone.
      try await contactStore.deleteContactById(conversationId)

      if isGroup {
        try await groupMemberStore.deleteAllMembersForGroup(groupId: conversationId)
        _ = try await groupRosterOutboxStore.clearGroup(groupId: conversationId)
        try await groupInviteStore.deleteInvitesForGroup(groupId: conversationId)
        try await groupInviteStore.deleteIncomingInvitesForGroup(groupId: conversationId)
      }

      try await conversationStore.deleteConversationById(conversationId)
      return DeletedConversation(
        ourDid: ourDid, forgottenPeerDids: forgottenPeerDids, attachmentFiles: attachmentFiles,
        pickedSources: pickedSources, chatDeleteQueued: chatDeleteQueued)
    }
    guard let deleted else { return }
    // The other devices of the account delete the chat too
    if deleted.chatDeleteQueued {
      await syncRecorder.withLock { $0 }?.chatDeleted(conversationId: conversationId)
    }
    // The ciphertext files go once no row names them any more, and so does what an item not yet
    // encrypted was to be prepared from: a camera recording's raw file too
    // (`docs/protocols/attachments.md`, "On the device")
    try await outgoingAttachments.deleteLocalFiles(deleted.attachmentFiles)
    outgoingAttachments.releaseSources(deleted.pickedSources)
    // Nothing receives on the DID any more: once the delete is committed, the writer sends its one
    // closing advertise, `wake: []` (`docs/protocols/push.md`, "Advertise attributes and hints")
    if let ourDid = deleted.ourDid {
      try await endDid(ourDid, peerDids: deleted.forgottenPeerDids, chatDeleteQueued: forEveryone)
    }
  }

  /// What follows a committed delete for the DID our side of the chat spoke from. A mailbox is
  /// closed on the mediator, then in the table, and the pay marks of both DIDs are forgotten; the
  /// close may wait for a link, so it runs on its own and the delete does not wait for it. It also
  /// gives the link up, so nothing retires the link before it. Any other DID gets its closing
  /// advertise and forgets its marks.
  private func endDid(_ ourDid: String, peerDids: [String], chatDeleteQueued: Bool = false)
    async throws
  {
    if let mailboxCloser, await mailboxCloser.isOpenMailbox(ourDid) {
      Task {
        // The `chat-delete` of a delete for everyone leaves from this mailbox: it goes first
        if chatDeleteQueued { await waitForChatDelete(from: ourDid) }
        await mailboxCloser.closeMailbox(ourDid: ourDid, peerDids: peerDids)
      }
      return
    }
    try await advertiseChanged(ourDid, endsWhistleLink: true)
    await payFunding?.forgetMarks(of: [ourDid] + peerDids)
  }

  /// Waits until no `chat-delete` is queued from `ourDid`, for at most two minutes.
  private func waitForChatDelete(from ourDid: String) async {
    for _ in 0..<24 {
      let queued = (try? await chatDeleteOutboxStore.getAll())?.contains { $0.ourDid == ourDid }
      if queued != true { return }
      try? await sleeper.sleep(for: .seconds(5))
    }
  }

  public func foldDirectConversation(_ conversationId: String, into keptId: String) async throws
    -> Bool
  {
    if KotlinText.equals(conversationId, keptId) { return false }

    let removedDid: String? = try await transaction {
      guard let entity = try await conversationStore.getConversationById(conversationId),
        let kept = try await conversationStore.getConversationById(keptId),
        [entity, kept].allSatisfy({
          KotlinText.equals($0.type, ConversationType.direct.rawValue)
            && KotlinText.equals($0.status, ConversationStatus.active.rawValue)
        })
      else { return nil }

      try await moveInto(keptId, entity)
      return ConversationMapper.toDomainModel(entity).participants.first(where: \.isCurrentUser)?
        .userId ?? ""
    }
    guard let removedDid else { return false }
    try await endDid(removedDid, peerDids: [])
    return true
  }

  /// The messages of `entity` go to `keptId`, and the row and its contact are deleted.
  private func moveInto(_ keptId: String, _ entity: ConversationRecord) async throws {
    let moved = try await messageStore.moveMessagesToConversation(
      fromConversationId: entity.id, toConversationId: keptId)
    if moved > 0 {
      try await conversationStore.addMovedMessageActivity(
        conversationId: keptId, unreadCount: entity.unreadCount, timestamp: entity.timestamp)
    }
    try await contactStore.deleteContactById(entity.id)
    try await conversationStore.deleteConversationById(entity.id)
  }

  public func mendDirectConversation(
    _ conversationId: String, into keptId: String, contactRestored: Bool,
    alongside: @escaping @Sendable () async throws -> Void
  ) async throws -> Bool {
    if KotlinText.equals(conversationId, keptId) { return false }

    let dids: (old: DidPair, new: DidPair)? = try await transaction {
      guard let fresh = try await conversationStore.getConversationById(conversationId),
        let kept = try await conversationStore.getConversationById(keptId),
        [fresh, kept].allSatisfy({
          KotlinText.equals($0.type, ConversationType.direct.rawValue)
            && KotlinText.equals($0.status, ConversationStatus.active.rawValue)
        }),
        let old = DidPair(kept), let new = DidPair(fresh)
      else { return nil }

      try await messageStore.rebindSender(conversationId: keptId, from: old.ours, to: new.ours)
      try await messageStore.rebindSender(conversationId: keptId, from: old.peer, to: new.peer)
      let participants = ConversationMapper.toDomainModel(kept).participants.map { side in
        var side = side
        side.userId = side.isCurrentUser ? new.ours : new.peer
        return side
      }
      try await conversationStore.takePairing(
        conversationId: keptId,
        participants: ConversationMapper.serializeParticipants(participants), of: fresh)
      try await alongside()
      try await moveInto(keptId, fresh)
      try await contactStore.setDid(contactId: keptId, did: new.peer)
      if contactRestored && fresh.verifiedVia == nil {
        try await messageStore.insertNewMessage(
          MessageControlOps.systemLine(
            conversationId: keptId, content: SystemLineCodec.restoredContent(did: new.peer),
            at: clock.currentTimeMillis))
      }
      return (old, new)
    }
    guard let dids else { return false }
    try await endDid(dids.old.ours, peerDids: [dids.old.peer])
    try await advertiseChanged(dids.new.ours, endsWhistleLink: false)
    return true
  }

  /// The two DIDs of a direct chat.
  private struct DidPair {
    let ours: String
    let peer: String

    /// Nil when `chat` does not name both.
    init?(_ chat: ConversationRecord) {
      let participants = ConversationMapper.toDomainModel(chat).participants
      guard let ours = participants.first(where: \.isCurrentUser)?.userId,
        let peer = participants.first(where: { !$0.isCurrentUser })?.userId,
        !AndroidText.isBlank(ours), !AndroidText.isBlank(peer), !KotlinText.equals(ours, peer)
      else { return nil }
      self.ours = ours
      self.peer = peer
    }
  }

  public func removePendingDirectConversation(_ conversationId: String, moveMessagesTo: String)
    async throws -> Bool
  {
    if KotlinText.equals(conversationId, moveMessagesTo) { return false }

    // One transaction, so the status checked here is still the status when the row goes: an
    // accept that activated this row in the meantime keeps it.
    let removedDid: String? = try await transaction {
      guard let entity = try await conversationStore.getConversationById(conversationId),
        KotlinText.equals(entity.type, ConversationType.direct.rawValue),
        KotlinText.equals(entity.status, ConversationStatus.pending.rawValue)
      else { return nil }
      guard let target = try await conversationStore.getConversationById(moveMessagesTo),
        KotlinText.equals(target.type, ConversationType.direct.rawValue)
      else { return nil }
      guard let peer = Self.peerDidOf(entity),
        let targetPeer = Self.peerDidOf(target), KotlinText.equals(peer, targetPeer)
      else { return nil }

      // A message routed here before the peer's other row went ACTIVE is the peer's, so it moves
      // to that row instead of going with this one. A contact is only written once a row goes
      // ACTIVE, so there is none to move; deleting by id keeps it that way.
      //
      // Known limitation: the message's `delivered` receipt already went out when it was stored,
      // from this row's DID (sendDeliveredReceipt reads our DID off the row the message was filed
      // in). When that is not the DID the peer paired with, as after a second scan of the same QR
      // code, the peer matches the receipt to nothing and keeps a single tick on the message. The
      // move does not resend it from the live row's DID.
      let moved = try await messageStore.moveMessagesToConversation(
        fromConversationId: conversationId, toConversationId: moveMessagesTo)
      if moved > 0 {
        try await conversationStore.addMovedMessageActivity(
          conversationId: moveMessagesTo, unreadCount: entity.unreadCount,
          timestamp: entity.timestamp)
      }
      try await contactStore.deleteContactById(conversationId)
      try await conversationStore.deleteConversationById(conversationId)
      return ConversationMapper.toDomainModel(entity).participants.first(where: \.isCurrentUser)?
        .userId ?? ""
    }
    guard let removedDid else { return false }
    // The removed row counts as deleted: its DID gets the closing advertise
    // (`docs/protocols/push.md`, "Advertise attributes and hints")
    try await endDid(removedDid, peerDids: [])
    return true
  }

  public func removeEmptyPendingDirect(_ conversationId: String) async throws -> Bool {
    let forgotten: [String]? = try await transaction {
      guard let entity = try await conversationStore.getConversationById(conversationId),
        KotlinText.equals(entity.type, ConversationType.direct.rawValue),
        KotlinText.equals(entity.status, ConversationStatus.pending.rawValue),
        try await messageStore.getLatestMessageForConversation(conversationId) == nil
      else { return nil }
      try await conversationStore.deleteConversationById(conversationId)
      return try await peerDidsListedNowhereElse(
        [Self.peerDidOf(entity)].compactMap(\.self), conversationId)
    }
    guard let forgotten else { return false }
    await payFunding?.forgetMarks(of: forgotten)
    return true
  }

  /// Those of `peerDids` that no conversation other than `conversationId` lists as a participant
  /// and no other group has a row for, so the delete of `conversationId` may end the DIDs it held
  /// for them.
  ///
  /// The same peer DID can be on two rows at once: a second scan of a QR code whose first scan is
  /// already ACTIVE writes a PENDING DIRECT row for the same peer, and deletes it again when its
  /// INVITE cannot be sent. That delete leaves the live row's DIDs alone.
  ///
  /// Two reads, however many DIDs a group has, the sources the group repository's
  /// `didsClaimedOutside` reads. Called inside the delete's transaction, so no row can list a DID
  /// between the check and the delete.
  private func peerDidsListedNowhereElse(_ peerDids: [String], _ conversationId: String)
    async throws -> [String]
  {
    if peerDids.isEmpty { return peerDids }
    var listedElsewhere = Set(
      try await groupMemberStore.getGroupDidsOutside(groupId: conversationId).map(CodeUnitKey.init))
    for participantsJson in try await conversationStore.getParticipantsOfOtherConversations(
      conversationId)
    {
      listedElsewhere.formUnion(
        ConversationMapper.participantIds(participantsJson).map(CodeUnitKey.init))
    }
    return peerDids.filter { !listedElsewhere.contains(CodeUnitKey($0)) }
  }

  /// The DID of the participant on a direct or whistle row that is not us, or nil when there is
  /// none.
  private static func peerDidOf(_ entity: ConversationRecord) -> String? {
    guard
      let peerDid = ConversationMapper.toDomainModel(entity).participants.first(where: {
        !$0.isCurrentUser
      })?.userId,
      !AndroidText.isBlank(peerDid)
    else { return nil }
    return peerDid
  }

  /// Also asks for our DID in the conversation to be advertised again when the mute starts or
  /// stops lasting always, so it takes `message` out of its wake types at once and an unmute puts
  /// it back (`docs/protocols/push.md`, "Advertise attributes and hints"). A timed mute is not
  /// advertised: nothing would advertise again when it ends. A whistle account is the exception: it
  /// is never advertised, so a mute there is local only.
  public func setConversationMuted(conversationId: String, mutedUntil: Int64?) async throws {
    let flips = try await flipsAlways(conversationId, to: mutedUntil)
    try await conversationStore.updateMuteStatus(
      conversationId: conversationId, mutedUntil: mutedUntil)
    if flips { try await readvertiseOurDidIn(conversationId) }
    await recordConversations([conversationId])
  }

  /// Whether setting `mutedUntil` on `conversationId` starts or ends an always mute.
  func flipsAlways(_ conversationId: String, to mutedUntil: Int64?) async throws -> Bool {
    let before = try await conversationStore.getConversationById(conversationId)?.mutedUntil
    return (before == .max) != (mutedUntil == .max)
  }

  public func setConversationDraft(conversationId: String, text: String?, replyToId: String?)
    async throws
  {
    try await conversationStore.setDraft(
      conversationId: conversationId, text: text, replyToId: text == nil ? nil : replyToId,
      at: text == nil ? nil : clock.currentTimeMillis)
  }

  public func setConversationBlocked(conversationId: String, blocked: Bool) async throws {
    try await conversationStore.setBlocked(conversationId: conversationId, blocked: blocked)
    try await readvertiseOurDidIn(conversationId)
    await recordConversations([conversationId])
  }

  /// Asks the advertise writer to advertise our DID in `conversationId` again, as the app stores
  /// it when the advertise is written. Returns at once; nothing is sent on a connection without
  /// `push/1`.
  public func readvertiseOurDidIn(_ conversationId: String) async throws {
    guard let entity = try await conversationStore.getConversationById(conversationId) else {
      return
    }
    if let ourDid = try await ourDidIn(ConversationMapper.toDomainModel(entity)) {
      try await advertiseChanged(ourDid, endsWhistleLink: false)
    }
  }

  /// The advertise after a change to the conversation `did` belongs to, unless `did` is a whistle
  /// account: that is never advertised, since the mediator would then tie it to this account. A
  /// whistle's deleted conversation ends its link instead (`endsWhistleLink`). A closed Navia
  /// cannot tell, and cannot advertise either, so nothing is sent.
  private func advertiseChanged(_ did: String, endsWhistleLink: Bool) async throws {
    let whistle: Bool
    do {
      whistle = try await whistleWire.carries(did)
    } catch is NaviaClosedError {
      return
    }
    if !whistle {
      mediatorAuthAdvertiser.advertiseLater(did)
    } else if endsWhistleLink {
      whistleWire.retire(did)
    }
  }

  public func observeUnreadCount() -> AsyncThrowingStream<Int, any Error> {
    conversationStore.observeUnreadCount()
  }
}
