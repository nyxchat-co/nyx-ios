import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// The invites we send, and the accepts that answer them.
extension GroupRepositoryImpl {
  public func sendGroupInvite(groupId: String, contactPairwiseDid: String, contactName: String)
    async -> AppResult<GroupInvite>
  {
    var resendWindowOpened = false
    var mayBeOut = false
    defer {
      if resendWindowOpened && !mayBeOut {
        inviteResends.release(groupId: groupId, contactPairwiseDid: contactPairwiseDid)
      }
    }
    do {
      try Task.checkCancellation()
      log.info("Sending group invite")

      guard let ourGroupDid = try await getOurGroupDid(groupId: groupId) else {
        return .error(GroupFailure.notGroupMember.appError)
      }

      guard let ourPairwiseDid = try await findOurPairwiseDid(contactPairwiseDid) else {
        return .error(GroupFailure.noDirectChat.appError)
      }

      // The invitee has no way to learn the group name or our name in the group other than from
      // this body: they have no conversation with the group yet.
      let groupConversation = try await conversationStore.getConversationById(groupId)
      let groupName = groupConversation?.displayName ?? ""
      // The group's disappearing-messages setting, once it has had one, so the invitee starts
      // under it
      let groupTimer = MessageControlOps.timerOf(groupConversation)
      let selfMember = try await groupMemberStore.getSelfMember(groupId: groupId)
      let inviterName: String
      if let selfMember {
        inviterName = selfMember.displayName
      } else {
        inviterName = try await ourDisplayName()
      }
      // Who created the group, when we know: the only DID the invitee will accept a removal from
      let adminDid = selfMember?.adminDid

      // A contact whose invite still waits gets that same invite again: same nonce, same row, so
      // the one accept settles it and the invitee's device finds the invite it may already hold
      let pending = try await groupInviteStore.getPendingInvitesForGroup(groupId: groupId)
        .first { KotlinText.equals($0.inviteePairwiseDid, contactPairwiseDid) }
      if pending != nil {
        // Joined through somebody else and tied to us since: nothing to send, no bundle to mint
        if try await getInviteStanding(groupId: groupId).memberPairwiseDids.contains(
          contactPairwiseDid)
        {
          return .error(GroupFailure.alreadyMember.appError)
        }
        if !inviteResends.tryAcquire(
          groupId: groupId, contactPairwiseDid: contactPairwiseDid, now: ContinuousClock.now)
        {
          return .error(GroupFailure.resendTooSoon.appError)
        }
        resendWindowOpened = true
      }

      if try await isFull(groupId) {
        log.warning("Refusing a group invite: the group is full")
        // The person is told: one that never left is not sent later on its own
        if let pending { try await groupInviteStore.dropQueuedInvite(nonce: pending.nonce) }
        return .error(GroupFailure.groupFull.appError)
      }

      let queued = pending?.status == GroupInviteStatus.queued.rawValue

      let nonce = pending?.nonce ?? Self.generateSecureNonce()

      var invite =
        try pending.map { try GroupMapper.toDomainModel($0) }
        ?? GroupInvite(
          id: WireLimits.newID(), groupId: groupId, inviteeContactId: contactPairwiseDid,
          inviterGroupDid: ourGroupDid, nonce: nonce, contactName: contactName,
          createdAt: clock.currentTimeMillis, status: .pending)

      // Store invite in database. Only the creator may invite back a contact the creator removed:
      // anybody else's invite would undo the removal (`docs/protocols/groups.md`). This
      // device can tell only for a contact it ties to a group DID the removal ended; the invitee's
      // device refuses the rest, and recordInviteAccept checks again. The check shares the
      // transaction with the write, so a removal applied in between cannot slip past it.
      let stored = try await transaction {
        let removed = try await readInviteTies(groupId: groupId).standing.removedPairwiseDids
        if removed.contains(CodeUnitKey(contactPairwiseDid)) { return false }
        if pending == nil {
          try await groupInviteStore.insertGroupInvite(GroupMapper.toEntity(invite))
        }
        return true
      }
      if !stored {
        log.warning("Refusing a group invite: the group's creator removed this contact")
        return .error(GroupFailure.rejoinRefused.appError)
      }

      // The keys the invitee starts the Olm session to our group DID from
      guard case .success(let bundle) = await naviaRepository.mintRatchetBundle(did: ourGroupDid)
      else {
        return .error(GroupFailure.invitePackFailed(errorType: "RatchetBundle").appError)
      }

      let body = GroupInviteBody(
        groupId: groupId, inviterGroupDid: ourGroupDid, nonce: nonce, groupName: groupName,
        inviterName: inviterName,
        // Whom the invite is for: a member's device answers an invite to a group it is already
        // in only when this is its own DID in our chat, and an accept links that contact only
        // when it names this DID back
        invitee: contactPairwiseDid, adminDid: adminDid, bundle: bundle, timer: groupTimer)
      let inviteMessage = Self.envelope(
        type: .groupInvite, from: ourPairwiseDid, to: [contactPairwiseDid], body: body.encoded())

      log.debug("Group invite message built")

      // The invitee answers to our group DID, and may have no token of their own to mark it with. A
      // linked device marks its own DID there, as the account's root is not its to name, and
      // nothing where it has none. A mailbox of its own is marked over that mailbox's link; any
      // other DID of its own no lookup knows, and the main socket takes its mark
      if let answered = try await devices.speakingDid(ourGroupDid) {
        let mark = PayMark(did: answered, kind: .in)
        if answered != ourGroupDid, try await usesMainSocket(answered) {
          _ = await payFunding?.fundIfMissing([mark], on: .main)
        } else {
          _ = await payFunding?.fundIfMissing([mark])
        }
      }

      // From a mailbox the invite leaves on that mailbox's own link, which is closed while idle:
      // the person waits on this send, so the link is brought up rather than the invite failed
      var reachable = webSocketRepository.isConnected
      if let mailboxWire, try await !usesMainSocket(ourPairwiseDid) {
        reachable = await mailboxWire.awaitUp(
          ourPairwiseDid, timeout: AppConstants.Mailbox.bringUpTimeout)
      }
      // A queued invite goes on waiting while it cannot leave, and is pending just before it does
      if queued {
        if !reachable { return .error(GroupFailure.socketNotConnected.appError) }
        if try await !groupInviteStore.markSending(nonce: nonce) {
          return .error(GroupFailure.notGroupMember.appError)
        }
        invite.status = .pending
      }
      if let answer = try await answerOnMailbox(
        inviteMessage, from: ourPairwiseDid, to: contactPairwiseDid)
      {
        // A refusal or a socket that was not there wrote nothing; a timeout or a drop may have
        // let the invite through
        switch answer {
        case .nacked, .unpaidAgain, .notConnected: break
        case .acked, .timedOut, .failed: mayBeOut = true
        }
        if answer != .acked { return .error(GroupFailure.socketRefused.appError) }
        log.info("Group invite sent successfully")
        return .success(invite)
      }

      let packResult = await naviaRepository.packRouted(
        inviteMessage, senderDID: ourPairwiseDid, recipientDID: contactPairwiseDid)

      switch packResult {
      case .success(let packed):
        if !webSocketRepository.isConnected {
          return .error(GroupFailure.socketNotConnected.appError)
        }
        mayBeOut = true
        do {
          try await webSocketRepository.sendPaid(packed, with: payFunding)
        } catch {
          // Only a send whose fate is unknown may have reached the mediator
          if !(error is SendUnconfirmedError || error is CancellationError) { mayBeOut = false }
          throw error
        }
        try await copyToDevices(inviteMessage, from: ourPairwiseDid, root: contactPairwiseDid)
        log.info("Group invite sent successfully")
        return .success(invite)
      case .error(let failure):
        try Task.checkCancellation()
        log.error("Failed to pack group invite: \(errorTypeName(failure))")
        // By type only, and without the Navia error as its cause: its text can quote DIDs, and
        // the caller logs this failure
        return .error(GroupFailure.invitePackFailed(errorType: errorTypeName(failure)).appError)
      case .loading:
        return .error(GroupFailure.unexpectedResult.appError)
      }
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Failed to send group invite: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  public func queueGroupInvites(
    groupId: String, invites: [(contactPairwiseDid: String, contactName: String)]
  ) async {
    do {
      guard let ourGroupDid = try await getOurGroupDid(groupId: groupId) else { return }
      try await transaction {
        let removed = try await readInviteTies(groupId: groupId).standing.removedPairwiseDids
        var waiting = Set(
          try await groupInviteStore.getPendingInvitesForGroup(groupId: groupId)
            .map { CodeUnitKey($0.inviteePairwiseDid) })
        for target in invites {
          let key = CodeUnitKey(target.contactPairwiseDid)
          if removed.contains(key) || !waiting.insert(key).inserted { continue }
          try await groupInviteStore.insertGroupInvite(
            GroupMapper.toEntity(
              GroupInvite(
                id: WireLimits.newID(), groupId: groupId,
                inviteeContactId: target.contactPairwiseDid, inviterGroupDid: ourGroupDid,
                nonce: Self.generateSecureNonce(), contactName: target.contactName,
                createdAt: clock.currentTimeMillis, status: .queued)))
        }
      }
    } catch {
      log.warning("Invites could not be queued: \(errorTypeName(error))")
    }
  }

  public func sendQueuedInvites(from ourDid: String?) async {
    do {
      for invite in try await groupInviteStore.getQueuedInvites() {
        try Task.checkCancellation()
        guard let pairwise = try await findOurPairwiseDid(invite.inviteePairwiseDid) else {
          continue
        }
        // A mailbox of its own is written only for itself, once its link is up
        if let ourDid {
          guard ourDid.utf8.elementsEqual(pairwise.utf8) else { continue }
        } else if await isolated.isIsolated(pairwise) {
          continue
        }
        _ = await sendGroupInvite(
          groupId: invite.groupId, contactPairwiseDid: invite.inviteePairwiseDid,
          contactName: invite.contactName)
      }
    } catch is CancellationError {
      return
    } catch {
      log.warning("Queued invites were not sent: \(errorTypeName(error))")
    }
  }

  public func getPendingOutgoingInvites(groupId: String) async throws -> [GroupInvite] {
    try GroupMapper.toDomainModels(
      try await groupInviteStore.getPendingInvitesForGroup(groupId: groupId))
  }

  /// One read of the group's rows, tombstones included, and of the invites that tie its group DIDs
  /// to contacts, in one transaction so they agree. A tie to a group DID the group has no row for
  /// says nothing: after our own leave the rows of the members current then are gone until a
  /// roster brings them back, and an invite to us can name a member no roster has named yet.
  public func getInviteStanding(groupId: String) async throws -> GroupInviteStanding {
    try await transaction {
      let standing = try await readInviteTies(groupId: groupId).standing
      return GroupInviteStanding(
        memberPairwiseDids: Set(standing.memberPairwiseDids.map(\.text)),
        invitedPairwiseDids: Set(standing.invitedPairwiseDids.map(\.text)),
        removedPairwiseDids: Set(standing.removedPairwiseDids.map(\.text)))
    }
  }

  /// What `readInviteTies(groupId:)` found: the contacts tied to a current member, to a tombstone
  /// the creator's removal left, and those an invite of ours to is PENDING, each set on its own,
  /// and whether we created the group. Its description names the counts only.
  private struct InviteTies: CustomStringConvertible {
    let weCreatedIt: Bool
    let members: Set<CodeUnitKey>
    let invited: Set<CodeUnitKey>
    let removed: Set<CodeUnitKey>

    /// `getInviteStanding(groupId:)`'s sets, keyed by code units.
    var standing:
      (
        memberPairwiseDids: Set<CodeUnitKey>, invitedPairwiseDids: Set<CodeUnitKey>,
        removedPairwiseDids: Set<CodeUnitKey>
      )
    {
      (
        members, invited.subtracting(members),
        weCreatedIt ? [] : removed.subtracting(members).subtracting(invited)
      )
    }

    var description: String {
      "InviteTies(members=\(members.count), invited=\(invited.count), removed=\(removed.count))"
    }
  }

  /// The body of `getInviteStanding(groupId:)`, inside the caller's transaction, and the reads
  /// `recordInviteAccept` checks an accept against.
  private func readInviteTies(groupId: String) async throws -> InviteTies {
    let allRows = try await groupMemberStore.getAllRowsForGroup(groupId: groupId)
    var rows: [CodeUnitKey: GroupMemberRecord] = [:]
    for row in allRows { rows[CodeUnitKey(row.groupDid)] = row }
    let ourRow = allRows.first(where: \.isSelf)
    let weCreatedIt = ourRow.map { Self.isCreator($0) } ?? false

    // pairwise DID -> group DID, from the accept of an invite of ours and from an invite to us
    var ties: [(pairwiseDid: String, groupDid: String)] = []
    var invited = Set<CodeUnitKey>()
    for invite in try await groupInviteStore.getAllInvitesForGroup(groupId: groupId) {
      if AndroidText.isBlank(invite.inviteePairwiseDid) { continue }
      if invite.status == GroupInviteStatus.pending.rawValue
        || invite.status == GroupInviteStatus.queued.rawValue
      {
        invited.insert(CodeUnitKey(invite.inviteePairwiseDid))
      }
      if let accepterGroupDid = invite.accepterGroupDid {
        ties.append((invite.inviteePairwiseDid, accepterGroupDid))
      }
    }
    for invite in try await groupInviteStore.getAcceptedIncomingInvites(groupId: groupId) {
      if AndroidText.isBlank(invite.inviterPairwiseDid) { continue }
      ties.append((invite.inviterPairwiseDid, invite.inviterGroupDid))
    }

    var members = Set<CodeUnitKey>()
    var removed = Set<CodeUnitKey>()
    for tie in ties {
      guard let row = rows[CodeUnitKey(tie.groupDid)], !row.isSelf else { continue }
      if row.leftAt == nil {
        members.insert(CodeUnitKey(tie.pairwiseDid))
      } else if row.leftReason == GroupMemberLeftReason.removed.rawValue {
        removed.insert(CodeUnitKey(tie.pairwiseDid))
      }
    }
    return InviteTies(
      weCreatedIt: weCreatedIt, members: members, invited: invited, removed: removed)
  }

  public func validateInviteAccept(nonce: String, groupId: String) async throws -> GroupInvite? {
    try await groupInviteStore.findAnswerableInvite(nonce: nonce, groupId: groupId)
      .map(GroupMapper.toDomainModel)
  }

  public func markInviteAccepted(
    nonce: String,
    accepterGroupDid: String,
    accepterName: String,
    accepterPairwiseDid: String?,
    receivedAt: Int64?
  ) async -> AppResult<GroupInviteAcceptOutcome> {
    do {
      try Task.checkCancellation()
      let acceptedAt = clock.currentTimeMillis

      // Read the invite, check it and the accepter's DID, mark the invite accepted and link it to
      // the accepter's DID, add the member, mirror the roster onto the conversation and queue that
      // roster for every other member as one unit. A half-applied accept leaves a member the
      // conversation cannot name, or a member the rest of the group never hears about: the accept
      // frame is already recorded as processed and the invite is no longer PENDING, so a roster
      // obligation that missed this commit would never come back. The checks share the
      // transaction with the writes they guard, so nothing can claim the DID or settle the invite
      // between the two. rosterLock keeps a delivery that is mid-flight from removing a row this
      // re-queues.
      let outcome = try await rosterLock.withLock {
        try await transaction {
          try await recordInviteAccept(
            nonce: nonce, accepterGroupDid: accepterGroupDid, accepterName: accepterName,
            accepterPairwiseDid: accepterPairwiseDid, acceptedAt: acceptedAt,
            lineAt: receivedAt ?? acceptedAt)
        }
      }

      switch outcome {
      case .joined:
        log.info("Invite accepted; a new member joined the group")
        return .success(.joined)
      case .alreadyMember:
        log.info("Invite accepted; the accepter was already a member of the group")
        return .success(.alreadyMember)
      case .leaveOwed:
        // The accepter joined through a group DID of ours we have since left, and their side now
        // lists it as a member. They get the leave every member got.
        log.info("Invite accepted after we left the group; telling the accepter we left")
        if let invite = try await groupInviteStore.findInviteByNonce(nonce) {
          _ = try await deliverLeave(groupId: invite.groupId)
        }
        return .error(GroupFailure.inviteCancelledByLeave.appError)
      case .inviteNotFound:
        return .error(GroupFailure.inviteNotFound.appError)
      case .inviteNotPending:
        log.warning("Refusing an invite accept: the invite is no longer pending")
        return .error(GroupFailure.inviteNotPending.appError)
      case .didInUse:
        log.warning(
          "Refusing an invite accept: the accepter's group DID is already in use on this device")
        return .error(GroupFailure.accepterDidInUse.appError)
      case .removedByCreator:
        log.warning(
          "Refusing an invite accept: the group's creator removed the contact it went to")
        try await deliverRefusal(nonce: nonce)
        return .error(GroupFailure.rejoinRefused.appError)
      case .groupFull:
        log.warning("Refusing an invite accept: the group is full")
        try await deliverRefusal(nonce: nonce)
        return .error(GroupFailure.groupFull.appError)
      }
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Failed to mark invite accepted: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// How `recordInviteAccept` ended. Only `joined` wrote a member and queued a roster;
  /// `alreadyMember` settled the invite alone, `leaveOwed` queued our leave for the accepter, and
  /// `removedByCreator` and `groupFull` marked the invite REJECTED and queued the answer that says
  /// so (`queueRefusal`).
  private enum InviteAcceptOutcome {
    case joined, alreadyMember, leaveOwed, inviteNotFound, inviteNotPending, didInUse
    case removedByCreator, groupFull
  }

  /// Drops the Olm session and pinned key between our DID in `groupId` and `memberGroupDid`, once
  /// the member is gone from the group: a member who is added again starts from a new bundle. It
  /// runs where the member's row becomes a tombstone (`tombstoneMember`), inside that transaction,
  /// and nowhere a removal or leave was refused or kept.
  func dropSessionOf(groupId: String, memberGroupDid: String) async throws {
    guard let ourGroupDid = try await groupMemberStore.getOurGroupDid(groupId: groupId) else {
      return
    }
    await naviaRepository.ratchetPeersRemoved(
      ourGroupDid: ourGroupDid, memberDids: [memberGroupDid])
  }

  /// Whether `groupId` has `AppConstants.Group.maxMembers` members, ourselves included.
  func isFull(_ groupId: String) async throws -> Bool {
    try await groupMemberStore.getOtherMemberDids(groupId: groupId).count + 1
      >= AppConstants.Group.maxMembers
  }

  /// The body of `markInviteAccepted`'s transaction. The caller holds `rosterLock` and runs this
  /// inside one transaction, so every check here still holds when the writes that follow it
  /// commit.
  ///
  /// - The invite is read here, not before: a group deleted in the meantime takes its invites
  ///   with it, and the member row would otherwise land in a group that is gone.
  /// - It has to still be PENDING. The inbound handler found it PENDING or CANCELLED
  ///   (`validateInviteAccept`) before calling in, outside this transaction.
  /// - A CANCELLED invite is one our own leave, or our removal, cancelled (`applyOwnLeave`,
  ///   `closeGroupWeWereRemovedFrom`). Its accepter has already written the group DID the invite
  ///   came from, ours then, in as a member, and that DID is gone. No member is written: the
  ///   accepter is queued for our `group-leave` from that DID, so their side stops sending to it,
  ///   unless the DID's keys are already deleted, when nothing can be sent from it. The invite
  ///   stays CANCELLED, and a repeated accept queues a second leave, which changes nothing on
  ///   their side.
  /// - A group DID names exactly one group. An accept from a DID this device already holds
  ///   elsewhere (`isDidClaimedElsewhere`) is refused: the invite stays PENDING and no roster is
  ///   queued. A DID that is already a member of this group needs no check.
  /// - An accept from a DID this group already lists is the answer of a device that joined
  /// through someone else (`docs/protocols/groups.md`, "Creating and joining"). It marks the invite
  /// accepted and leaves the member's row, the conversation and the roster queue alone: the group
  /// has not changed.
  /// - Only the creator may invite back a member the creator removed (`docs/protocols/groups.md`,
  /// "Ponovni poziv"), and the removal can arrive after the invite went out. So when we did not
  /// create the group, an accept from a new DID is refused while the contact the invite went to is
  /// tied to a tombstone the creator's removal left, and to no current member (`readInviteTies`).
  /// The invite is marked REJECTED and the accepter is told (`queueRefusal`), as for an accept
  /// into a full group.
  /// - The invite records `accepterGroupDid` as the group DID its contact answered from, when the
  ///   accept names that contact as `accepterPairwiseDid` (`linkAccepter`).
  private func recordInviteAccept(
    nonce: String,
    accepterGroupDid: String,
    accepterName: String,
    accepterPairwiseDid: String?,
    acceptedAt: Int64,
    lineAt: Int64
  ) async throws -> InviteAcceptOutcome {
    guard let invite = try await groupInviteStore.findInviteByNonce(nonce) else {
      return .inviteNotFound
    }
    if invite.status == GroupInviteStatus.cancelled.rawValue {
      if try await endedGroupMembershipStore.areKeysDeleted(ourGroupDid: invite.inviterGroupDid) {
        // Nothing can be packed from that DID any more, and the mediator was told it receives
        // nothing: no leave can reach the accepter
        log.warning(
          "An accept of a cancelled invite is owed a leave from a group DID whose keys are gone")
        return .leaveOwed
      }
      try await groupLeaveOutboxStore.enqueue([
        GroupLeaveOutboxRecord(
          groupId: invite.groupId, recipientDid: accepterGroupDid,
          ourGroupDid: invite.inviterGroupDid, queuedAt: acceptedAt)
      ])
      return .leaveOwed
    }
    if invite.status != GroupInviteStatus.pending.rawValue { return .inviteNotPending }

    let knownRow = try await groupMemberStore.getMember(
      groupId: invite.groupId, groupDid: accepterGroupDid)
    if knownRow == nil, try await isDidClaimedElsewhere(accepterGroupDid, groupId: invite.groupId) {
      return .didInUse
    }
    if knownRow == nil, try await isRemovedByCreator(invite) {
      try await groupInviteStore.updateInviteStatusByNonce(
        nonce: nonce, status: GroupInviteStatus.rejected.rawValue)
      try await queueRefusal(invite, accepterGroupDid: accepterGroupDid, queuedAt: acceptedAt)
      return .removedByCreator
    }
    if knownRow == nil, try await isFull(invite.groupId) {
      try await groupInviteStore.updateInviteStatusByNonce(
        nonce: nonce, status: GroupInviteStatus.rejected.rawValue)
      try await queueRefusal(invite, accepterGroupDid: accepterGroupDid, queuedAt: acceptedAt)
      return .groupFull
    }

    try await groupInviteStore.updateInviteStatusByNonce(
      nonce: nonce, status: GroupInviteStatus.accepted.rawValue)

    if let knownRow {
      // Our own row, or a member who left, is not somebody we invited: nothing to link
      if !knownRow.isSelf && knownRow.leftAt == nil {
        try await linkAccepter(
          invite, accepterGroupDid: accepterGroupDid, accepterPairwiseDid: accepterPairwiseDid)
      }
      return .alreadyMember
    }

    try await groupMemberStore.insertMember(
      GroupMemberRecord(
        groupId: invite.groupId, groupDid: accepterGroupDid, displayName: accepterName,
        isSelf: false, addedAt: acceptedAt, addedByDid: invite.inviterGroupDid))
    try await linkAccepter(
      invite, accepterGroupDid: accepterGroupDid, accepterPairwiseDid: accepterPairwiseDid)

    try await updateConversationParticipants(groupId: invite.groupId)
    try await dropRefusal(invite, accepterGroupDid: accepterGroupDid)

    try await queueRoster(groupId: invite.groupId, queuedAt: acceptedAt)
    try await controlOutbox?().oweGroupInfo(
      groupId: invite.groupId, memberDids: [accepterGroupDid])

    try await writeMemberLine(
      groupId: invite.groupId, event: .joined, memberDid: accepterGroupDid, byDid: nil, at: lineAt)

    return .joined
  }

  /// Queues the answer to an accept of `invite` that we refuse (`docs/protocols/groups.md`, "A
  /// refused accept"), inside `recordInviteAccept`'s transaction: for `accepterGroupDid` alone,
  /// from the group DID the invite came from, and with nothing written about the group here. The
  /// group's creator removes the accepter, which closes the group on their side; anybody else
  /// queues a row that goes out as `group-refused` (`deliverQueuedLeave`).
  private func queueRefusal(
    _ invite: GroupInviteRecord, accepterGroupDid: String, queuedAt: Int64
  ) async throws {
    guard let us = try await groupMemberStore.getSelfMember(groupId: invite.groupId) else { return }
    if Self.isCreator(us) {
      try await groupRemoveOutboxStore.enqueue([
        GroupRemoveOutboxRecord(
          groupId: invite.groupId, removedDid: accepterGroupDid, recipientDid: accepterGroupDid,
          ourGroupDid: invite.inviterGroupDid, queuedAt: queuedAt)
      ])
    } else {
      try await groupLeaveOutboxStore.enqueue([
        GroupLeaveOutboxRecord(
          groupId: invite.groupId, recipientDid: accepterGroupDid,
          ourGroupDid: invite.inviterGroupDid, queuedAt: queuedAt)
      ])
    }
  }

  /// Drops the refusal of an earlier accept that still waits to reach `accepterGroupDid`, whom
  /// `invite` has just brought in: sent now, it would close the group on their side.
  private func dropRefusal(_ invite: GroupInviteRecord, accepterGroupDid: String) async throws {
    _ = try await groupLeaveOutboxStore.remove(
      groupId: invite.groupId, ourGroupDid: invite.inviterGroupDid, recipientDid: accepterGroupDid)
    _ = try await groupRemoveOutboxStore.remove(
      groupId: invite.groupId, removedDid: accepterGroupDid, recipientDid: accepterGroupDid)
  }

  /// Sends what `queueRefusal` queued for the invite of `nonce`; what cannot go out now stays
  /// queued for the reconnect sweep.
  private func deliverRefusal(nonce: String) async throws {
    guard let invite = try await groupInviteStore.findInviteByNonce(nonce) else { return }
    _ = try await deliverRemove(groupId: invite.groupId)
    _ = try await deliverLeave(groupId: invite.groupId)
  }

  /// Records on `invite` that the contact it went to answered from `accepterGroupDid`
  /// (`docs/protocols/groups.md`, "Creating and joining"). Runs inside `recordInviteAccept`'s
  /// transaction.
  ///
  /// The nonce only proves that the accept's author saw our invite, not that our invite was
  /// addressed to them: a contact can relay it to somebody else, whose accept then carries the
  /// same nonce. So the accept has to name the contact the invite went to, `accepterPairwiseDid`
  /// equal to the invite's pairwise DID, and an accept that names nobody (an older client) or
  /// somebody else links nobody. The link is also written only where it agrees with everything
  /// this device already knows about the group: a group DID answers for one contact, a contact
  /// answers from one group DID at a time, and an invite to us that tied either of them to
  /// somebody else wins. A group DID of the contact's whose membership ended here, by a leave or a
  /// removal, is not in the way: a contact invited again joins under a new group DID
  /// (`docs/protocols/groups.md`). Otherwise the invite stays accepted, as any accept leaves
  /// it, and links nobody. The link is written once and never overwritten.
  private func linkAccepter(
    _ invite: GroupInviteRecord, accepterGroupDid: String, accepterPairwiseDid: String?
  ) async throws {
    guard let accepterPairwiseDid else {
      log.debug(
        "Not linking an invite to the group DID that accepted it: the accept names no pairwise DID"
      )
      return
    }
    if !KotlinText.equals(accepterPairwiseDid, invite.inviteePairwiseDid) {
      log.warning(
        "Not linking an invite to the group DID that accepted it: the accept names a contact the "
          + "invite did not go to")
      return
    }
    if try await groupInviteStore.isLinkContradicted(
      groupId: invite.groupId, pairwiseDid: invite.inviteePairwiseDid, groupDid: accepterGroupDid)
    {
      log.warning(
        "Not linking an invite to the group DID that accepted it: the link contradicts one "
          + "already held")
      return
    }
    try await groupInviteStore.recordAccepterGroupDid(
      nonce: invite.nonce, accepterGroupDid: accepterGroupDid)
  }

  /// Whether the contact `invite` went to is one the group's creator removed, and only the
  /// creator may let back in: we did not create the group, and this device ties the contact to a
  /// tombstone a removal left and to no current member (`readInviteTies`). An invite of ours to
  /// them that is still PENDING does not count against it, unlike in `getInviteStanding`: it is
  /// the invite being checked. Runs inside `recordInviteAccept`'s transaction.
  private func isRemovedByCreator(_ invite: GroupInviteRecord) async throws -> Bool {
    if AndroidText.isBlank(invite.inviteePairwiseDid) { return false }
    let ties = try await readInviteTies(groupId: invite.groupId)
    let invitee = CodeUnitKey(invite.inviteePairwiseDid)
    return !ties.weCreatedIt && ties.removed.contains(invitee) && !ties.members.contains(invitee)
  }
}
