import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// The invites we receive, and our answers to them.
extension GroupRepositoryImpl {
  public func storeIncomingInvite(_ invite: IncomingGroupInvite) async -> AppResult<Void> {
    do {
      try Task.checkCancellation()
      if let existing = try await groupInviteStore.findIncomingInvite(
        nonce: invite.nonce, groupId: invite.groupId),
        !Self.isOpenToResend(existing)
      {
        log.debug("Incoming invite already exists, skipping")
        return .success(())
      }

      // A group invite only ever travels over a pairwise channel we already established. Without
      // a DIRECT conversation behind the sender this is a stranger, and storing it would put their
      // chosen group name and display name straight into a full-screen modal on the user's device.
      guard let directConversation = try await findDirectConversation(invite.inviterPairwiseDid)
      else {
        log.warning("Ignoring group invite: no chat with this DID")
        return .success(())
      }

      // Accepting would write the inviter's group DID into this group, so an invite naming a DID
      // that is already spoken for is dropped before it reaches the modal.
      if try await isInviterGroupDidUnusable(invite) {
        log.warning(
          "Ignoring a group invite: the inviter's group DID is already in use on this device")
        return .success(())
      }

      // Prefer the name we already know the inviter by over the one they put in the body: the
      // local DIRECT conversation is the name the user recognises, and it is not
      // attacker-controlled. A hidden chat gives no name to anything outside it.
      var resolved = invite
      if !directConversation.isHidden,
        let knownName = Self.peerName(of: directConversation, invite.inviterPairwiseDid),
        !AndroidText.isBlank(knownName)
      {
        resolved.inviterName = knownName
      }
      // Our DID in the chat the invite came over: the DID an invite meant for us names
      let ourPairwiseDid = directConversation.participants.first(where: \.isCurrentUser)?.userId

      switch try await transaction({
        try await storeResolvedInvite(resolved, ourPairwiseDid: ourPairwiseDid)
      }) {
      case .duplicate:
        log.debug("Incoming invite already exists, skipping")
      case .pending:
        log.info("Stored incoming group invite")
      case .refusedRejoin:
        log.warning(
          "Stored a group invite as rejected: the group's creator removed us, and only the "
            + "creator may invite us back")
      case .acceptedUnanswered:
        log.info(
          "Stored an invite to a group we are already in as accepted; its inviter is not a "
            + "member we know, or it is not addressed to us")
      case .answerQueued:
        log.info("Stored an invite to a group we are already in as accepted; answering it")
        try await answerFromOurMembership(groupId: resolved.groupId)
      }
      return .success(())
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Failed to store incoming invite: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// What `storeResolvedInvite` wrote, and whether the inviter is owed our answer.
  private enum StoredInvite {
    /// The same invite was stored in the meantime; nothing was written.
    case duplicate

    /// We are not in the group: the invite waits for the user in the modal.
    case pending

    /// We are not in the group, its creator removed us, and the invite is not the creator's own:
    /// it is stored as REJECTED and never reaches the modal (`isRejoinRefused`).
    case refusedRejoin

    /// We are in the group, and the invite's group DID is not a current member we know, or the
    /// invite is not addressed to our pairwise DID.
    case acceptedUnanswered

    /// We are in the group, the inviter is a current member, and the invite is addressed to our
    /// DID in the chat it came over: the answer is queued in the invite answer outbox.
    case answerQueued
  }

  private static func waitsForUser(_ invite: IncomingGroupInviteRecord) -> Bool {
    invite.status == GroupInviteStatus.pending.rawValue
      || invite.status == GroupInviteStatus.revived.rawValue
  }

  /// Whether the same invite arriving again goes through the checks once more. One the user
  /// ignored (REJECTED) is taken back as REVIVED, once: ignoring that ends it as IGNORED, which
  /// stays dropped so a modified sender cannot keep asking. One that still waits is settled when
  /// we have joined the group since.
  private static func isOpenToResend(_ invite: IncomingGroupInviteRecord) -> Bool {
    invite.status == GroupInviteStatus.rejected.rawValue || waitsForUser(invite)
  }

  /// The write half of `storeIncomingInvite`, run in one transaction so the membership the
  /// outcome rests on is read where the invite is written.
  ///
  /// Two people can invite the same person to the same group (Bob and Carol both invite David).
  /// Once we have our own member row there is nothing left to accept, so the invite is stored as
  /// accepted: it never reaches the modal, no group DID is minted, and the group is not written
  /// again. The row still names the inviter, which lets the picker show them as already in the
  /// group. The inviter is owed an answer (`docs/protocols/groups.md`, "Creating and joining") only
  /// when the invite's group DID is a current member of the group other than us: the answer carries
  /// our group DID, and an inviter the group does not list could be anybody who knows the group id.
  /// The invite also has to be addressed to `ourPairwiseDid`, our DID in the chat it came over.
  /// Nothing else in the body says whom the invite was for, so a contact could otherwise relay us
  /// an invite a member sent to them, and our answer would settle that invite in the member's name
  /// for them.
  ///
  /// The answer owed is queued here, in the transaction that stores the invite, so it cannot be
  /// lost between the commit and the send: the frame that brought the invite is processed once.
  ///
  /// Without our own member row, the invite waits for the user, unless the group's creator
  /// removed us and the invite is not the creator's own (`isRejoinRefused`): that one is stored as
  /// REJECTED.
  private func storeResolvedInvite(_ invite: IncomingGroupInvite, ourPairwiseDid: String?)
    async throws -> StoredInvite
  {
    let existing = try await groupInviteStore.findIncomingInvite(
      nonce: invite.nonce, groupId: invite.groupId)
    if let existing, !Self.isOpenToResend(existing) { return .duplicate }

    guard let selfRow = try await groupMemberStore.getSelfMember(groupId: invite.groupId) else {
      // Stored all the same, so a repeat of the frame is a duplicate, but never offered
      let refused = try await isRejoinRefused(invite)
      // A waiting invite stays as it is; an ignored one, sent again by its inviter, takes its row
      // back and shows once more
      if let existing, refused || Self.waitsForUser(existing) { return .duplicate }
      let status =
        refused
        ? GroupInviteStatus.rejected
        : (existing == nil ? GroupInviteStatus.pending : GroupInviteStatus.revived)
      try await groupInviteStore.insertIncomingInvite(
        GroupMapper.toIncomingEntity(
          invite, id: existing?.id ?? WireLimits.newID(), status: status.rawValue))
      return refused ? .refusedRejoin : .pending
    }
    // An invite still waiting in the modal, sent again after we joined through somebody else, is
    // settled now and answered like a first one, so its inviter learns we are a member
    if let existing, !Self.waitsForUser(existing) { return .duplicate }

    try await groupInviteStore.insertIncomingInvite(
      GroupMapper.toIncomingEntity(
        invite, id: existing?.id ?? WireLimits.newID(),
        status: GroupInviteStatus.accepted.rawValue))
    let inviter = try await groupMemberStore.getMember(
      groupId: invite.groupId, groupDid: invite.inviterGroupDid)
    let inviterIsCurrentMember = inviter.map { !$0.isSelf && $0.leftAt == nil } ?? false
    guard inviterIsCurrentMember, let ourPairwiseDid, let invitee = invite.inviteePairwiseDid,
      KotlinText.equals(invitee, ourPairwiseDid)
    else { return .acceptedUnanswered }

    try await groupInviteAnswerOutboxStore.enqueue(
      GroupInviteAnswerOutboxRecord(
        groupId: invite.groupId, nonce: invite.nonce, inviterGroupDid: invite.inviterGroupDid,
        ourGroupDid: selfRow.groupDid, ourPairwiseDid: ourPairwiseDid,
        queuedAt: invite.receivedAt))
    return .answerQueued
  }

  /// Answers an invite to a group we are already in (`docs/protocols/groups.md`, "Creating and
  /// joining"), right after the transaction that queued the answer: `group-invite-accept` from the
  /// group DID we already hold there, naming the pairwise DID the invite was addressed to, the
  /// frame a normal accept sends. The inviter then marks their invite accepted and learns which of
  /// the group's DIDs the contact they invited is. Whatever does not go out now stays queued for
  /// the reconnect sweep.
  ///
  /// - Throws: `CancellationError` only.
  private func answerFromOurMembership(groupId: String) async throws {
    if case .success(let fanOut) = try await deliverInviteAnswers(groupId: groupId) {
      if fanOut.isComplete {
        log.info("Answered an invite to a group we are already in from our group DID there")
      } else {
        log.warning(
          "Could not answer an invite to a group we are already in yet; the answer stays queued")
      }
    }
  }

  public func getGroupsWithPendingInviteAnswer() async throws -> [String] {
    try await groupInviteAnswerOutboxStore.getGroupsWithQueuedAnswer()
  }

  public func resendPendingInviteAnswer(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await reportingCancellation {
      try await self.deliverInviteAnswers(
        groupId: groupId, from: ourDid, sweeping: ourDid == nil)
    }
  }

  /// Works through `groupId`'s invite answer outbox under `rosterLock`.
  ///
  /// - Throws: `CancellationError` only.
  private func deliverInviteAnswers(
    groupId: String, from ourDid: String? = nil, sweeping: Bool = false
  ) async throws -> AppResult<GroupFanOutResult> {
    do {
      try Task.checkCancellation()
      return .success(
        try await rosterLock.withLock {
          try await deliverQueuedInviteAnswers(
            groupId: groupId, from: ourDid, sweeping: sweeping)
        })
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.error("Invite answer delivery failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// Sends every answer still queued for `groupId`. The caller holds `rosterLock`.
  ///
  /// - An answer is owed only while the group is ACTIVE for us under the group DID it was queued
  ///   from, and only to an inviter who is still a current member: the group's whole queue goes
  ///   when it is not ours any more, and a row unsent when either of the other two changed.
  /// - Each answer carries the invite's nonce, the name our member row holds now and the queued
  ///   `invitee`, under a fresh message id; a second answer to the same invite finds it no longer
  ///   PENDING on the inviter's side and changes nothing there.
  /// - A row is removed only after its frame has been ACKed by the mediator. A failed pack or a
  ///   refused frame keeps it queued; a connection lost mid-pass keeps the rest.
  private func deliverQueuedInviteAnswers(
    groupId: String, from ourDid: String?, sweeping: Bool
  ) async throws -> GroupFanOutResult {
    var queued: [GroupInviteAnswerOutboxRecord] = []
    for row in try await groupInviteAnswerOutboxStore.getQueued(groupId: groupId)
    where ourDid == nil || row.ourGroupDid == ourDid {
      if await !leftToItsMailbox(row.ourGroupDid, sweeping: sweeping) { queued.append(row) }
    }
    if queued.isEmpty { return GroupFanOutResult(sent: 0, queued: 0) }

    let ourRow = try await groupMemberStore.getSelfMember(groupId: groupId)
    let active =
      try await conversationStore.getConversationById(groupId)?.status
      == ConversationStatus.active.rawValue
    guard let ourRow, active else {
      let dropped = try await groupInviteAnswerOutboxStore.clearGroup(groupId: groupId)
      log.info(
        "Dropped \(dropped) queued invite answer(s) for a group that is no longer active for us")
      return GroupFanOutResult(sent: 0, queued: 0)
    }

    var pending: [GroupInviteAnswerOutboxRecord] = []
    for row in queued {
      let inviter = try await groupMemberStore.getMember(
        groupId: groupId, groupDid: row.inviterGroupDid)
      let owed =
        KotlinText.equals(row.ourGroupDid, ourRow.groupDid)
        && (inviter.map { !$0.isSelf && $0.leftAt == nil } ?? false)
      if owed {
        pending.append(row)
      } else {
        try await groupInviteAnswerOutboxStore.remove(groupId: groupId, nonce: row.nonce)
      }
    }
    if pending.isEmpty { return GroupFanOutResult(sent: 0, queued: 0) }

    if !webSocketRepository.isConnected,
      try await anyUsesMainSocket(pending.map(\.ourGroupDid))
    {
      log.warning("Socket not connected; \(pending.count) invite answer(s) stay queued")
      return GroupFanOutResult(sent: 0, queued: pending.count)
    }

    var sent = 0
    for row in pending {
      try Task.checkCancellation()
      let envelope = Self.inviteAcceptEnvelope(
        fromGroupDid: row.ourGroupDid, inviterGroupDid: row.inviterGroupDid, groupId: groupId,
        nonce: row.nonce, ourName: ourRow.displayName, ourPairwiseDid: row.ourPairwiseDid)
      let viaMailbox = try await sentOnMailbox(
        envelope, from: row.ourGroupDid, to: row.inviterGroupDid)
      if viaMailbox == false { continue }
      if viaMailbox == nil {
        // Packed through NaviaManager for the reason deliverQueuedRoster gives
        let packed: RoutedFrame
        do {
          packed = try await naviaManager.packRouted(
            envelope, from: row.ourGroupDid, to: row.inviterGroupDid)
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          log.error("Failed to pack an invite answer: \(errorTypeName(error))")
          continue
        }

        do {
          try await webSocketRepository.sendPaid(packed, with: payFunding)
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          log.warning("Socket refused an invite answer: \(errorTypeName(error))")
          if !webSocketRepository.isConnected { break }
          continue
        }
        if try await !copyToDevices(
          envelope, from: row.ourGroupDid, root: row.inviterGroupDid)
        {
          continue
        }
      }
      try await groupInviteAnswerOutboxStore.remove(groupId: groupId, nonce: row.nonce)
      sent += 1
    }

    if sent < pending.count {
      log.warning("Invite answers reached \(sent) of \(pending.count) inviter(s)")
    }
    return GroupFanOutResult(sent: sent, queued: pending.count - sent)
  }

  /// Sends `group-invite-accept` for `invite` from `fromGroupDid` to the inviter's group DID, with
  /// the invite's nonce, `ourName` and, as `invitee`, `ourPairwiseDid`: our DID in the chat the
  /// invite came over, which the inviter links to `fromGroupDid` only when it is the DID they
  /// invited. No `invitee` when `ourPairwiseDid` is nil. Group DID to group DID.
  ///
  /// - Returns: nil once the mediator ACKed the frame, or when it was written and no answer came
  ///   (`SendUnconfirmedError`); the failure when packing fails or the socket is not connected.
  /// - Throws: what the socket throws when it refuses the frame, and `MediatorNackedError` for a
  ///   NACK; `CancellationError` when the
  ///   task is cancelled.
  private func sendInviteAccept(
    fromGroupDid: String,
    invite: IncomingGroupInvite,
    ourName: String,
    ourPairwiseDid: String?
  ) async throws -> AppError? {
    let acceptMessage = Self.inviteAcceptEnvelope(
      fromGroupDid: fromGroupDid, inviterGroupDid: invite.inviterGroupDid,
      groupId: invite.groupId, nonce: invite.nonce, ourName: ourName,
      ourPairwiseDid: ourPairwiseDid)

    log.debug("Accept message built")

    // The accept is the first message of the Olm session: the pre-key message from our new group DID
    guard let inviterBundle = invite.bundle else {
      return GroupFailure.acceptPackFailed(errorType: "NoRatchetBundle").appError
    }
    let started = await naviaRepository.startRatchetSession(
      ourDid: fromGroupDid, peerDid: invite.inviterGroupDid, bundle: inviterBundle)
    // Keys the engine refuses are refused again on every tap: the caller drops the invite
    if case .error(.validationError) = started { return GroupFailure.inviteKeysRefused.appError }
    guard case .success = started else {
      return GroupFailure.acceptPackFailed(errorType: "RatchetSession").appError
    }

    if let answer = try await answerOnMailbox(
      acceptMessage, from: fromGroupDid, to: invite.inviterGroupDid)
    {
      switch answer {
      case .acked:
        return nil
      case .timedOut:
        // Written, and the answer did not come: as on the main socket, the join goes on
        log.warning("The invite accept was not confirmed - the join goes on")
        return nil
      default:
        return GroupFailure.socketRefused.appError
      }
    }
    let packResult = await naviaRepository.packRouted(
      acceptMessage, senderDID: fromGroupDid, recipientDID: invite.inviterGroupDid)

    switch packResult {
    case .success(let packed):
      if !webSocketRepository.isConnected {
        return GroupFailure.socketNotConnected.appError
      }
      do {
        try await webSocketRepository.sendPaid(packed, with: payFunding)
      } catch is SendUnconfirmedError {
        // Written, and the answer did not come: the inviter may already have the accept and list
        // this DID, so it is kept and the join goes on. If the accept never arrived, the inviter's
        // roster never lists us, as for any lost accept.
        log.warning("The invite accept was not confirmed - the join goes on")
      }
      try await copyToDevices(acceptMessage, from: fromGroupDid, root: invite.inviterGroupDid)
      return nil
    case .error(let failure):
      try Task.checkCancellation()
      // By type only, and without the Navia error as its cause: its text can quote DIDs
      return GroupFailure.acceptPackFailed(errorType: errorTypeName(failure)).appError
    case .loading:
      return GroupFailure.unexpectedResult.appError
    }
  }

  /// The `group-invite-accept` envelope from `fromGroupDid` to `inviterGroupDid`: the invite's
  /// group and nonce, `ourName` and, as `invitee`, `ourPairwiseDid` when there is one. Each call
  /// mints a fresh message id.
  private static func inviteAcceptEnvelope(
    fromGroupDid: String,
    inviterGroupDid: String,
    groupId: String,
    nonce: String,
    ourName: String,
    ourPairwiseDid: String?
  ) -> String {
    envelope(
      type: .groupInviteAccept, from: fromGroupDid, to: [inviterGroupDid],
      body: GroupInviteAcceptBody(
        groupId: groupId, nonce: nonce, name: ourName, invitee: ourPairwiseDid
      ).encoded())
  }

  public func incomingInvite(groupId: String, inviterGroupDid: String) async throws -> NamedInvite {
    if let id = try await groupInviteStore.incomingInviteId(
      groupId: groupId, inviterGroupDid: inviterGroupDid)
    {
      return .invite(id)
    }
    let own = try await groupMemberStore.getSelfMember(groupId: groupId)
    return own != nil && own?.leftAt == nil ? .member : .unknown
  }

  public func getPendingIncomingInvites() -> AsyncThrowingStream<[IncomingGroupInvite], any Error> {
    let combined = combineLatest([
      mapStream(groupInviteStore.getPendingIncomingInvites()) { InviteSource.rows($0) },
      mapStream(conversationStore.observeKnownContacts()) { InviteSource.contacts($0) },
    ])
    return distinctUntilChanged(
      mapStream(combined) { sources in
        var invites: [IncomingGroupInvite] = []
        var contacts: [String: KnownContact] = [:]
        for source in sources {
          switch source {
          case .rows(let value): invites = GroupMapper.toIncomingDomainModels(value)
          case .contacts(let value): contacts = value
          }
        }
        return invites.map { invite in
          var invite = invite
          invite.inviterNickname = contacts[invite.inviterPairwiseDid]?.nickname
          return invite
        }
      })
  }

  private enum InviteSource: Sendable {
    case rows([IncomingGroupInviteRecord])
    case contacts([String: KnownContact])
  }

  public func acceptIncomingInvite(inviteId: String, ourDisplayName: String) async -> AppResult<
    String
  > {
    do {
      try Task.checkCancellation()
      log.info("Accepting group invite")

      guard let inviteEntity = try await groupInviteStore.getIncomingInviteById(inviteId) else {
        return .error(GroupFailure.inviteNotFound.appError)
      }

      let invite = GroupMapper.toIncomingDomainModel(inviteEntity)

      // Two people can invite the same person to the same group (Bob and Carol both invite
      // David). Running the accept again would generate a second group DID and re-insert the
      // conversation, and because `insertConversation` is REPLACE and messages cascade on
      // conversation delete, that silently wipes the group's entire history. Treat the duplicate
      // as already handled. storeIncomingInvite stores an invite that arrives once we are in the
      // group as accepted; this covers one that was still pending when we joined, or was stored
      // before that check.
      if try await groupMemberStore.getSelfMember(groupId: invite.groupId) != nil {
        log.info("Already a member of this group; marking duplicate invite handled")
        try await groupInviteStore.updateIncomingInviteStatus(
          inviteId: inviteId, status: GroupInviteStatus.accepted.rawValue)
        return .success(invite.groupId)
      }

      // Only the group's creator may bring us back into a group the creator removed us from. The
      // same check storeIncomingInvite makes, for an invite that was already PENDING when the
      // removal arrived. Refused before a group DID is minted, and marked REJECTED so the modal
      // does not offer it again.
      if try await isRejoinRefused(invite) {
        try await groupInviteStore.updateIncomingInviteStatus(
          inviteId: inviteId, status: GroupInviteStatus.rejected.rawValue)
        log.warning(
          "Refusing a group invite: the group's creator removed us, and only the creator may "
            + "invite us back")
        return .error(GroupFailure.rejoinRefused.appError)
      }

      // The same check storeIncomingInvite makes, for invites stored before it did. Refused
      // before a group DID is minted, advertised or announced to the inviter.
      if try await isInviterGroupDidUnusable(invite) {
        try await rejectUnusableInvite(inviteId)
        return refusedForUnusableInviterDid()
      }

      // Generate our group DID for this group, with the same mediator origin as createGroup
      guard let mediatorEndpoint = mediatorOrigin.origin else {
        return .error(.generalError(message: "Mediator origin is not configured"))
      }
      let ourGroupDid = try await mintReceiveDid(uri: mediatorEndpoint)
      log.debug("Generated our group DID")

      // Until the join commits, nothing on this device holds the DID, while the AUTH below can
      // leave it registered with the mediator. Every exit before the commit (a failed AUTH or
      // send, the refusal inside the transaction, a throw or a cancellation) withdraws it as a
      // leave withdraws its DID: the closing advertise, in a task of its own that the caller's
      // cancellation does not reach. Android leaves it registered (parity.md, Group DID of a
      // failed create or accept).
      var joined = false
      defer { if !joined { mediatorAuthAdvertiser.advertiseLater(ourGroupDid) } }

      // Send AUTH for this DID
      if let failure = try await sendAuthForDid(ourGroupDid) { return .error(failure) }

      // Send group-invite-accept from our new group DID to the inviter's, naming our DID in the
      // chat the invite came over
      if let failure = try await sendInviteAccept(
        fromGroupDid: ourGroupDid, invite: invite, ourName: ourDisplayName,
        ourPairwiseDid: try await findOurPairwiseDid(invite.inviterPairwiseDid))
      {
        if (failure.cause as? GroupFailure) == .inviteKeysRefused {
          try await rejectUnusableInvite(inviteId)
          log.warning("Refusing a group invite: the ratchet engine refused the inviter's keys")
        }
        return .error(failure)
      }

      let joinedAt = clock.currentTimeMillis

      joined = try await transaction {
        // Checked again where the inviter's group DID is written. The mediator can take up to
        // 30 s (AppConstants.Mediator.authAckTimeout) to ACK our new DID, and a roster applied in
        // the meantime can give the inviter's DID to another group. The refusal ends like the one
        // above: nothing but the REJECTED status is written. The accept has already gone out, so
        // the inviter lists us in a group this device never joins.
        if try await isInviterGroupDidUnusable(invite) {
          try await rejectUnusableInvite(inviteId)
          return false
        }

        try await groupInviteStore.updateIncomingInviteStatus(
          inviteId: inviteId, status: GroupInviteStatus.accepted.rawValue)

        // Add ourselves to the group, with the creator the invite names: the only DID a removal
        // is accepted from (`docs/protocols/groups.md`, "Leaving and removal")
        try await groupMemberStore.insertMember(
          GroupMemberRecord(
            groupId: invite.groupId, groupDid: ourGroupDid, displayName: ourDisplayName,
            isSelf: true, addedAt: joinedAt, addedByDid: invite.inviterGroupDid,
            adminDid: invite.adminDid.flatMap { AndroidText.isBlank($0) ? nil : $0 }))

        try await groupMemberStore.insertMember(
          GroupMemberRecord(
            groupId: invite.groupId, groupDid: invite.inviterGroupDid,
            displayName: invite.inviterName, isSelf: false, addedAt: joinedAt, addedByDid: nil))

        // Name the conversation after the group, not the inviter. The rest of the roster arrives
        // in the group-members broadcast the inviter sends once they process this accept; until
        // then the conversation holds the two members we already know about.
        try await createGroupConversation(
          groupId: invite.groupId,
          groupName: AndroidText.isBlank(invite.groupName) ? invite.inviterName : invite.groupName,
          timer: invite.timer)
        // A group we left kept its conversation, CLOSED, with its history. Joining it again under
        // the new group DID opens that same conversation again.
        let reopened =
          try await conversationStore.updateStatusIfMatches(
            conversationId: invite.groupId, expectedStatus: ConversationStatus.closed.rawValue,
            newStatus: ConversationStatus.active.rawValue) > 0
        if reopened {
          try await fileOurOldMessagesUnder(groupId: invite.groupId, ourNewGroupDid: ourGroupDid)
        }
        // Who left the group while we were out of it may have named the admin after the one the
        // invite names. Nothing is kept for a group we were not in, so this closes none
        _ = try await resolveAdmin(groupId: invite.groupId, at: joinedAt, lineAt: joinedAt)
        try await updateConversationParticipants(groupId: invite.groupId)
        return true
      }
      if !joined { return refusedForUnusableInviterDid() }
      await newChat?.contactActive(conversationId: invite.groupId)

      log.info("Group invite accepted successfully")
      return .success(invite.groupId)
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Failed to accept group invite: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  public func rejectIncomingInvite(inviteId: String) async -> AppResult<Void> {
    do {
      try Task.checkCancellation()
      // An invite the user already ignored once and its inviter sent again ends here for good
      let revived =
        try await groupInviteStore.getIncomingInviteById(inviteId)?.status
        == GroupInviteStatus.revived.rawValue
      try await groupInviteStore.updateIncomingInviteStatus(
        inviteId: inviteId,
        status: (revived ? GroupInviteStatus.ignored : GroupInviteStatus.rejected).rawValue)
      log.info("Group invite rejected")
      return .success(())
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Failed to reject group invite: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }
}
