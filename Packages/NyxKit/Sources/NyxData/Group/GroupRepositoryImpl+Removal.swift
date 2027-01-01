import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// Removing a member from a group, being removed, and the keys of ended memberships.
extension GroupRepositoryImpl {
  public func recordMemberRemoved(
    groupId: String, senderGroupDid: String, removedGroupDid: String, receivedAt: Int64?,
    left: Bool, deliveredAt: Int64?
  ) async -> AppResult<GroupRemoveOutcome> {
    do {
      try Task.checkCancellation()
      let removedAt = clock.currentTimeMillis
      // Taken as it arrived, not out of the mediator's queue: either clock may be a little ahead of
      // the other
      let window = AppConstants.Group.liveRemovalWindow.wholeMilliseconds
      let live = deliveredAt.map { abs(removedAt - $0) <= window } ?? false
      // Only a device that was away can have missed a leave: anywhere else the creator would be
      // passing off a removal as one
      let missedLeave = left && catchUps?.isJustBack() == true
      // The checks share the transaction with the writes they guard, as a leave's do
      let applied = try await rosterLock.withLock {
        try await transaction {
          try await applyMemberRemoval(
            groupId: groupId, senderGroupDid: senderGroupDid, removedDid: removedGroupDid,
            removedAt: removedAt, lineAt: receivedAt ?? removedAt, left: missedLeave, live: live)
        }
      }
      if let dueAt = applied.dueAt { catchUps?.wakeAt(dueAt) }
      // The DID we were removed from is given up: its closing advertise, then the leave that is owed
      try await finishClosing(groupId: groupId, closed: applied)
      return .success(applied.outcome)
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Recording a group-remove failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// What `applyMemberRemoval` did, the group DID of ours it closed, if it closed the group, and
  /// whether that left a `group-leave` queued. Its description names no DID.
  struct RemovalApplied: CustomStringConvertible {
    let outcome: GroupRemoveOutcome
    var closedGroupDid: String?
    var leaveOwed = false
    /// When the leave that is owed may go, nil for at once.
    var dueAt: Int64?

    var description: String {
      "RemovalApplied(\(outcome.rawValue), closed=\(closedGroupDid != nil), leaveOwed=\(leaveOwed))"
    }
  }

  /// The body of `recordMemberRemoved`'s transaction. The caller holds `rosterLock`.
  ///
  /// Only the admin may remove a member, and the admin is the group DID our own row records for the
  /// group: from the invite we accepted, from a roster of the member we joined through, or from the
  /// leave of the admin before (`resolveAdmin`). Nothing a removal carries can change who that is.
  /// While our row records none, and from a current member who is not the admin, the removal is
  /// kept for later (`keepUntilCreatorKnown`).
  private func applyMemberRemoval(
    groupId: String,
    senderGroupDid: String,
    removedDid: String,
    removedAt: Int64,
    lineAt: Int64,
    left: Bool,
    live: Bool
  ) async throws -> RemovalApplied {
    // A member who moved to a new DID is removed through the DID they moved to
    let removedGroupDid = try await groupMemberStore.currentDidOf(groupId: groupId, did: removedDid)
    guard let ourRow = try await groupMemberStore.getSelfMember(groupId: groupId) else {
      return RemovalApplied(outcome: .notOurGroup)
    }
    let ourGroupDids = try await groupMemberStore.getAllOurGroupDids()
    if Self.containsText(ourGroupDids, senderGroupDid) {
      return RemovalApplied(outcome: .ourOwnDid)
    }

    guard let creatorDid = ourRow.adminDid, KotlinText.equals(senderGroupDid, creatorDid) else {
      // Somebody who is not here will never be the admin; a member may be the next one, whose
      // predecessor's leave has not reached us
      if ourRow.adminDid != nil {
        let sender = try await groupMemberStore.getMember(
          groupId: groupId, groupDid: senderGroupDid)
        guard let sender, !sender.isSelf, sender.leftAt == nil else {
          return RemovalApplied(outcome: .notCreator)
        }
      }
      return RemovalApplied(
        outcome: try await keepUntilCreatorKnown(
          groupId: groupId, ourRow: ourRow, ourGroupDids: ourGroupDids,
          senderGroupDid: senderGroupDid, removedGroupDid: removedGroupDid, receivedAt: removedAt))
    }
    return try await applyCreatorRemoval(
      groupId: groupId, ourRow: ourRow, ourGroupDids: ourGroupDids, creatorDid: creatorDid,
      removedDid: removedGroupDid, removedAt: removedAt, lineAt: lineAt, left: left, live: live)
  }

  /// Keeps a removal that cannot be applied yet, inside `applyMemberRemoval`'s transaction
  /// (`docs/protocols/groups.md`, "Leaving and removal"): `ourRow` records no admin, or another one
  /// than its sender. The sender's outbox lets go of a removal once its frame reaches the socket,
  /// so dropping it here would lose it for good.
  ///
  /// Only what can be told without the admin is checked now, and a frame that fails it is not
  /// kept: a sender who left the group can never be its admin, a removal naming its own sender
  /// would name the admin, and a member who is already gone or another of our own group DIDs
  /// leaves nothing to remove. The rest, the sender above all, is checked once our row names the
  /// admin (`settlePendingRemovals`).
  ///
  /// Any authenticated DID can send one, so the kept rows are bounded per sender, not per group: a
  /// bound per group would let a flood from anybody who knows the group id push out the creator's
  /// removal, the one row that counts. A sender who is a current member keeps at most
  /// `AppConstants.Group.maxPendingRemovalsPerMember` removals, and a new one pushes out their own
  /// oldest. Every other sender, a DID the group has no row for yet, shares
  /// `AppConstants.Group.maxPendingRemovalsFromNonMembers` with the rest of them, and pushes out
  /// only their oldest. The creator is almost always a member we know by the time its removal
  /// arrives: the roster of the member we joined through names it.
  private func keepUntilCreatorKnown(
    groupId: String,
    ourRow: GroupMemberRecord,
    ourGroupDids: [String],
    senderGroupDid: String,
    removedGroupDid: String,
    receivedAt: Int64
  ) async throws -> GroupRemoveOutcome {
    let sender = try await groupMemberStore.getMember(groupId: groupId, groupDid: senderGroupDid)
    if let sender, sender.isSelf || sender.leftAt != nil { return .notCreator }
    if KotlinText.equals(removedGroupDid, senderGroupDid) { return .namesCreator }
    if !KotlinText.equals(removedGroupDid, ourRow.groupDid),
      Self.containsText(ourGroupDids, removedGroupDid)
    {
      return .didInUse
    }
    if try await groupMemberStore.getMember(groupId: groupId, groupDid: removedGroupDid)?.leftAt
      != nil
    {
      return .alreadyGone
    }

    try await groupPendingRemovalStore.insert(
      GroupPendingRemovalRecord(
        groupId: groupId, senderDid: senderGroupDid, removedDid: removedGroupDid,
        receivedAt: receivedAt))
    // A sender with a row here is a current member: those who left were refused above
    let pushedOut =
      sender != nil
      ? try await groupPendingRemovalStore.trimSender(
        groupId: groupId, senderDid: senderGroupDid,
        keep: AppConstants.Group.maxPendingRemovalsPerMember)
      : try await groupPendingRemovalStore.trimNonMemberSenders(
        groupId: groupId, keep: AppConstants.Group.maxPendingRemovalsFromNonMembers)
    if pushedOut > 0 {
      log.warning(
        "Too many removals kept from one source; dropped the oldest \(pushedOut)")
    }
    return .pendingCreator
  }

  /// Applies the removals kept for `groupId` whose sender our row now names as the admin, inside
  /// the caller's transaction; the caller holds `rosterLock`. It runs when a roster records the
  /// admin (`applyMemberRoster`) and when a leave hands the group on (`resolveAdmin`).
  ///
  /// The admin's rows are applied oldest first, with every check a removal from the admin gets
  /// (`applyCreatorRemoval`), and go; with `crossed`, the admins the group went through since the
  /// last one our row named, each in turn. One of another current member stays, as they may be the
  /// admin later, and so does one of a member who left and named somebody, as the walk may yet cross
  /// them; one of anybody else goes, as does one older than
  /// `AppConstants.Group.pendingRemovalMaxAge`. One that removes us closes the group, and nothing
  /// after it applies.
  ///
  /// - Returns: what the removal that closed the group left owed, or nil when the group is still
  ///   open.
  func settlePendingRemovals(groupId: String, at: Int64, crossed: [String] = []) async throws
    -> RemovalApplied?
  {
    try await groupPendingRemovalStore.deleteReceivedBefore(
      at - AppConstants.Group.pendingRemovalMaxAge.wholeMilliseconds)
    let kept = try await groupPendingRemovalStore.getForGroup(groupId: groupId)
    if kept.isEmpty { return nil }

    guard let ourRow = try await groupMemberStore.getSelfMember(groupId: groupId),
      let creatorDid = ourRow.adminDid
    else { return nil }
    let ourGroupDids = try await groupMemberStore.getAllOurGroupDids()

    var bySender: [CodeUnitKey: (did: String, rows: [GroupPendingRemovalRecord])] = [:]
    for row in kept {
      let did = try await groupMemberStore.currentDidOf(groupId: groupId, did: row.senderDid)
      bySender[CodeUnitKey(did), default: (did, [])].rows.append(row)
    }

    var applied = 0
    for admin in distinctTexts(crossed + [creatorDid]) {
      for row in bySender.removeValue(forKey: CodeUnitKey(admin))?.rows ?? [] {
        try await groupPendingRemovalStore.delete(id: row.id)
        let result = try await applyCreatorRemoval(
          groupId: groupId, ourRow: ourRow, ourGroupDids: ourGroupDids, creatorDid: admin,
          removedDid: row.removedDid, removedAt: at, lineAt: at,
          heldIt: Self.containsText(crossed, admin))
        if Self.writtenRemovals.contains(result.outcome) { applied += 1 }
        if result.closedGroupDid != nil { return result }
      }
    }
    for (did, rows) in bySender.values {
      let sender = try await groupMemberStore.getMember(groupId: groupId, groupDid: did)
      let mayBeAdmin =
        sender.map {
          !$0.isSelf
            && ($0.leftAt == nil
              || $0.leftReason == GroupMemberLeftReason.left.rawValue && $0.adminDid != nil)
        } ?? false
      if mayBeAdmin { continue }
      for row in rows { try await groupPendingRemovalStore.delete(id: row.id) }
    }
    if applied > 0 { log.info("Applied \(applied) removal(s) kept from the admin") }
    return nil
  }

  /// Applies a removal from `creatorDid`, the creator `ourRow` records, inside the caller's
  /// transaction; the caller holds `rosterLock`.
  ///
  /// A creator who left removes nobody, and the frame cannot name the creator. A creator we hold
  /// no row for yet is not one who left: we joined through somebody else, and the roster that
  /// names the creator is still on its way.
  ///
  /// A DID the group has no row for gets a removal's tombstone, unless this device holds it
  /// elsewhere (`isDidClaimedElsewhere`): it is a member we have not heard of yet, and a roster
  /// that still lists it, sent before its sender applied the removal, then finds the tombstone and
  /// does not add it.
  ///
  /// With `left` the creator says that the member left, to somebody who may have missed it: the
  /// same writes, recorded as a leave. It never closes the group on us as a leave of our own.
  private func applyCreatorRemoval(
    groupId: String,
    ourRow: GroupMemberRecord,
    ourGroupDids: [String],
    creatorDid: String,
    removedDid: String,
    removedAt: Int64,
    lineAt: Int64,
    left: Bool = false,
    live: Bool = false,
    heldIt: Bool = false
  ) async throws -> RemovalApplied {
    let reason: GroupMemberLeftReason = left ? .left : .removed
    let removedGroupDid = try await groupMemberStore.currentDidOf(groupId: groupId, did: removedDid)
    let sender = try await groupMemberStore.getMember(groupId: groupId, groupDid: creatorDid)
    // `heldIt`: a removal they sent while they were the admin, kept until the group was seen to
    // have been theirs
    if let sender, sender.isSelf || (sender.leftAt != nil && !heldIt) {
      return RemovalApplied(outcome: .notCreator)
    }
    if KotlinText.equals(removedGroupDid, creatorDid) {
      return RemovalApplied(outcome: .namesCreator)
    }

    if KotlinText.equals(removedGroupDid, ourRow.groupDid) {
      // An answer that leaves the moment the removal arrives would show that both come from one
      // group
      let longest = AppConstants.Group.removedAnswerMaxDelay.wholeMilliseconds
      let notBefore = live ? removedAt + Int64(draw() * Double(longest + 1)) : nil
      let leaveOwed = try await closeGroupWeWereRemovedFrom(
        groupId: groupId, ourGroupDid: ourRow.groupDid, reason: .removed, removedAt: removedAt,
        tellEveryone: live, remover: creatorDid, notBefore: notBefore)
      return RemovalApplied(
        outcome: .removedUs, closedGroupDid: ourRow.groupDid, leaveOwed: leaveOwed,
        dueAt: leaveOwed ? notBefore : nil)
    }
    // Our own DID in another group is not a member of this one
    if Self.containsText(ourGroupDids, removedGroupDid) {
      return RemovalApplied(outcome: .didInUse)
    }

    guard
      let member = try await groupMemberStore.getMember(groupId: groupId, groupDid: removedGroupDid)
    else {
      let buried = try await buryUnknown(
        removedGroupDid, groupId: groupId, at: removedAt, reason: reason)
      return RemovalApplied(outcome: buried ? .removedUnknown : .didInUse)
    }
    if member.leftAt != nil { return RemovalApplied(outcome: .alreadyGone) }

    try await tombstoneMember(
      groupId: groupId, memberGroupDid: removedGroupDid, at: removedAt, reason: reason)
    try await writeMemberLine(
      groupId: groupId, event: left ? .left : .removed, memberDid: removedGroupDid,
      byDid: left ? nil : creatorDid, at: lineAt)
    return RemovalApplied(outcome: .removed)
  }

  /// Writes the tombstone of `did`, gone from `groupId` before we heard of them; false, and nothing
  /// written, when this device holds the DID elsewhere.
  private func buryUnknown(
    _ did: String, groupId: String, at: Int64, reason: GroupMemberLeftReason
  ) async throws -> Bool {
    if try await isDidClaimedElsewhere(did, groupId: groupId) { return false }
    try await groupMemberStore.insertMember(
      GroupMemberRecord(
        groupId: groupId, groupDid: did,
        // Nobody has named them to us, and nothing of theirs will reach the group
        displayName: "", isSelf: false, addedAt: at, leftAt: at, leftReason: reason.rawValue))
    return true
  }

  /// Closes a group whose admin removed us, inside the transaction of that removal
  /// (`applyCreatorRemoval`), or one that never took us in (`recordMemberLeft`): what our own leave
  /// writes (`applyOwnLeave`). With `tellEveryone`, a removal taken as it arrived, the `group-leave`
  /// is owed to every current member but the `remover`, none of them before `notBefore`: one whose
  /// app takes no removal from an admin the group was handed to learns from it that we are gone.
  /// Taken late, it is owed only to the current members who joined through our invites. The admin
  /// told every member it knew, and a member who joined through us may not be one of them yet:
  /// telling the group about them was our roster's job, and that queue goes with the group. A member
  /// who already applied the removal changes nothing on our leave.
  ///
  /// The membership is recorded as ended for `reason`, a removal or an invite that never took us
  /// in, both of which the chat and the chat list show as a removal, and its DID's keys are deleted
  /// later, once nothing is owed from it
  /// (`deleteKeysOfEndedMemberships`): the leave goes first.
  ///
  /// - Returns: whether a `group-leave` was queued.
  func closeGroupWeWereRemovedFrom(
    groupId: String, ourGroupDid: String, reason: GroupMemberLeftReason, removedAt: Int64,
    tellEveryone: Bool = false, remover: String? = nil, notBefore: Int64? = nil
  ) async throws -> Bool {
    let told =
      if tellEveryone {
        try await groupMemberStore.getOtherMemberDids(groupId: groupId)
      } else {
        try await groupMemberStore.getOtherMemberDidsAddedBy(
          groupId: groupId, addedByDid: ourGroupDid)
      }
    let recipients = told.filter { did in !(remover.map { KotlinText.equals($0, did) } ?? false) }
    // As in `applyOwnLeave`: a refusal still queued from this DID is not one of the leaves owed now
    try await groupLeaveOutboxStore.dropQueued(ourGroupDid: ourGroupDid, before: .max)
    if !recipients.isEmpty {
      try await groupLeaveOutboxStore.enqueue(
        recipients.map {
          GroupLeaveOutboxRecord(
            groupId: groupId, recipientDid: $0, ourGroupDid: ourGroupDid, queuedAt: removedAt)
        })
      if let notBefore {
        try await groupLeaveOutboxStore.setDelay(
          groupId: groupId, ourGroupDid: ourGroupDid, notBefore: notBefore)
      }
    }

    try await recordEndedMembership(
      groupId: groupId, ourGroupDid: ourGroupDid, reason: reason, endedAt: removedAt)
    try await clearGroupQueuesAndMembers(groupId: groupId)
    return !recipients.isEmpty
  }

  /// What our own leave and a removal of us both write after the leave is queued: the group's
  /// roster queue, the invite answers it still owes, the removals it kept for an unknown creator
  /// and the frames it kept for senders its roster did not name go, its pending outgoing invites
  /// become CANCELLED, every current member row goes, ours included, and the conversation is
  /// CLOSED.
  func clearGroupQueuesAndMembers(groupId: String) async throws {
    try await groupRosterOutboxStore.clearGroup(groupId: groupId)
    try await groupInviteAnswerOutboxStore.clearGroup(groupId: groupId)
    try await groupPendingRemovalStore.clearGroup(groupId: groupId)
    try await groupPendingFrameStore.clearGroup(groupId: groupId)
    try await groupInviteStore.cancelPendingInvitesForGroup(groupId: groupId)
    try await groupMemberStore.deleteCurrentMembersForGroup(groupId: groupId)
    try await conversationStore.updateStatus(
      conversationId: groupId, status: ConversationStatus.closed.rawValue)
  }

  func recordEndedMembership(
    groupId: String, ourGroupDid: String, reason: GroupMemberLeftReason, endedAt: Int64
  ) async throws {
    try await endedGroupMembershipStore.record(
      EndedGroupMembershipRecord(
        ourGroupDid: ourGroupDid, groupId: groupId, reason: reason.rawValue, endedAt: endedAt))
  }

  public func removeMember(groupId: String, memberGroupDid: String, heard: HeardAction?) async
    -> AppResult<GroupFanOutResult>
  {
    // A task of its own, which the caller's cancellation does not reach, for the reason leaveGroup
    // gives: once the removal commits, its first delivery has to follow, and the caller is a
    // screen's task.
    await Task {
      await self.reportingCancellation {
        do {
          return try await self.removeAndTell(
            groupId: groupId, memberGroupDid: memberGroupDid, heard: heard)
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          self.log.error("Removing a group member failed: \(errorTypeName(error))")
          return .error(Self.appError(error))
        }
      }
    }.value
  }

  /// The body of `removeMember`: the removal's transaction, then its first delivery.
  private func removeAndTell(groupId: String, memberGroupDid: String, heard: HeardAction?)
    async throws -> AppResult<GroupFanOutResult>
  {
    let removedAt = clock.currentTimeMillis
    let recipients = try await rosterLock.withLock {
      try await transaction {
        let recipients = try await applyRemovalAsCreator(
          groupId: groupId, did: memberGroupDid, removedAt: removedAt, heard: heard != nil)
        if recipients != nil {
          try await sync?.memberRemoved(groupId: groupId, memberDid: memberGroupDid, heard: heard)
        }
        return recipients
      }
    }

    guard let recipients else {
      log.warning(
        "Refusing to remove a member: not a current member of an active group we created")
      return .error(GroupFailure.memberNotRemovable.appError)
    }

    log.info("Removed a group member; telling \(recipients) member(s)")
    // The removal has committed whatever this delivery does: a failure leaves the rows queued for
    // the reconnect sweep
    let delivered = try await deliverRemove(groupId: groupId).value
    await sync?.flushChat(groupId)
    await payFunding?.forgetMarks(of: [memberGroupDid])
    return .success(delivered ?? GroupFanOutResult(sent: 0, queued: recipients))
  }

  /// The body of `removeMember`'s transaction. The caller holds `rosterLock`.
  ///
  /// - Only an ACTIVE group whose creator our own row says we are, and only a current member other
  ///   than us.
  /// - The members owed the removal are read before the member's row changes: every current
  ///   member other than us, the removed member included, who would otherwise keep sending to the
  ///   group and never learn why nothing comes back. A member a roster adds later is queued for it
  ///   then (`queueOurRemovalsFor`).
  /// - The member's row becomes a tombstone with reason `REMOVED`, as a receiver writes it.
  /// - A member only our other device knew (`heard`) gets a tombstone too, so that no later roster
  ///   adds them. Nobody is told: that device told the group.
  ///
  /// - Returns: how many members are owed the removal, or nil when nothing was written.
  private func applyRemovalAsCreator(groupId: String, did: String, removedAt: Int64, heard: Bool)
    async throws -> Int?
  {
    guard let conversation = try await conversationStore.getConversationById(groupId),
      conversation.type == ConversationType.group.rawValue,
      conversation.status == ConversationStatus.active.rawValue,
      let ourRow = try await groupMemberStore.getSelfMember(groupId: groupId),
      Self.isCreator(ourRow)
    else { return nil }
    let memberGroupDid = try await groupMemberStore.currentDidOf(groupId: groupId, did: did)
    let member = try await groupMemberStore.getMember(groupId: groupId, groupDid: memberGroupDid)
    if member == nil, heard, try await canBuryUnknown(groupId: groupId),
      try await buryUnknown(memberGroupDid, groupId: groupId, at: removedAt, reason: .removed)
    {
      return 0
    }
    guard let member, !member.isSelf, member.leftAt == nil
    else { return nil }

    let recipients = try await groupMemberStore.getOtherMemberDids(groupId: groupId)
    try await groupRemoveOutboxStore.enqueue(
      recipients.map {
        GroupRemoveOutboxRecord(
          groupId: groupId, removedDid: memberGroupDid, recipientDid: $0,
          ourGroupDid: ourRow.groupDid, queuedAt: removedAt)
      })
    try await tombstoneMember(
      groupId: groupId, memberGroupDid: memberGroupDid, at: removedAt, reason: .removed,
      keepSession: true)
    try await writeMemberLine(
      groupId: groupId, event: .removed, memberDid: memberGroupDid, byDid: ourRow.groupDid,
      at: removedAt)
    return recipients.count
  }

  /// Whether `groupId` can take another tombstone of a member we never knew: a linked device in the
  /// wrong hands could name any number of them.
  private func canBuryUnknown(groupId: String) async throws -> Bool {
    try await groupMemberStore.getAllRowsForGroup(groupId: groupId).count {
      $0.leftReason == GroupMemberLeftReason.removed.rawValue && $0.displayName.isEmpty
    } < Self.maxUnknownRemoved
  }

  /// Queues every removal we made in `groupId` for `newMemberDids`, members a roster just added,
  /// when `ourRow` says we are the group's admin. In a group that was handed to us only those who
  /// have said that they know us as its admin get them (`GroupMemberStore.takeOurRemovals`); the
  /// others do once they say so. Runs inside `applyMemberRoster`'s transaction; the caller holds
  /// `rosterLock`.
  ///
  /// A removal goes to the members current when it was made. A member who joined through somebody
  /// else afterwards got that member's roster, which still lists whoever its sender has not seen
  /// removed yet, and nobody else would ever tell them. A tombstone with reason `REMOVED` is the
  /// removal of an admin, ours or one before us, since a removal is taken only from the admin.
  ///
  /// - Returns: how many rows were queued.
  func queueOurRemovalsFor(
    groupId: String, ourRow: GroupMemberRecord, newMemberDids: [String], queuedAt: Int64
  ) async throws -> Int {
    if newMemberDids.isEmpty || !Self.isCreator(ourRow) { return 0 }
    let taking = try await groupMemberStore.takeOurRemovals(
      groupId: groupId, ourGroupDid: ourRow.groupDid, dids: newMemberDids)
    if taking.isEmpty { return 0 }
    let removedDids = try await groupMemberStore.getRemovedMemberDids(groupId: groupId)
    if removedDids.isEmpty { return 0 }

    let rows = removedDids.flatMap { removedDid in
      taking.map { recipientDid in
        GroupRemoveOutboxRecord(
          groupId: groupId, removedDid: removedDid, recipientDid: recipientDid,
          ourGroupDid: ourRow.groupDid, queuedAt: queuedAt)
      }
    }
    try await groupRemoveOutboxStore.enqueue(rows)
    log.info(
      "Queued \(removedDids.count) earlier removal(s) for \(taking.count) member(s) a "
        + "roster added")
    return rows.count
  }

  public func getGroupsWithPendingRemove() async throws -> [String] {
    try await groupRemoveOutboxStore.getGroupsWithQueuedRemove()
  }

  public func resendPendingRemove(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await reportingCancellation {
      try await self.deliverRemove(groupId: groupId, from: ourDid, sweeping: ourDid == nil)
    }
  }

  /// Works through `groupId`'s remove outbox under `rosterLock`.
  ///
  /// - Throws: `CancellationError` only.
  func deliverRemove(groupId: String, from ourDid: String? = nil, sweeping: Bool = false)
    async throws -> AppResult<GroupFanOutResult>
  {
    do {
      try Task.checkCancellation()
      return .success(
        try await rosterLock.withLock {
          try await deliverQueuedRemove(groupId: groupId, from: ourDid, sweeping: sweeping)
        })
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.error("Remove delivery failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// Sends `group-remove` to every member still queued for `groupId`. The caller holds
  /// `rosterLock`.
  ///
  /// As `deliverQueuedLeave` does: one envelope per removed member and group DID of ours, under a
  /// fresh message id, addressed to every member it is still owed to, and a row removed only once
  /// its frame has been ACKed by the mediator. A second removal at a member who already applied one
  /// changes nothing there. A row a `GroupCatchUp` queued for later waits for its time, and one
  /// whose recipient is no longer a member goes unsent, unless it is the removed member's own.
  private func deliverQueuedRemove(groupId: String, from ourDid: String?, sweeping: Bool)
    async throws -> GroupFanOutResult
  {
    let now = clock.currentTimeMillis
    var pending: [GroupRemoveOutboxRecord] = []
    for row in try await groupRemoveOutboxStore.getQueued(groupId: groupId)
    where !GroupCatchUp.isForLater(row.queuedAt, now: now)
      && (ourDid == nil || row.ourGroupDid == ourDid)
    {
      if await leftToItsMailbox(row.ourGroupDid, sweeping: sweeping) { continue }
      if !KotlinText.equals(row.recipientDid, row.removedDid),
        try await groupMemberStore.getMember(groupId: groupId, groupDid: row.recipientDid)?.leftAt
          != nil
      {
        try await groupRemoveOutboxStore.remove(
          groupId: groupId, removedDid: row.removedDid, recipientDid: row.recipientDid)
      } else {
        pending.append(row)
      }
    }
    if pending.isEmpty { return GroupFanOutResult(sent: 0, queued: 0) }

    if !webSocketRepository.isConnected, try await anyUsesMainSocket(pending.map(\.ourGroupDid)) {
      log.warning("Socket not connected; removal stays queued for \(pending.count) member(s)")
      return GroupFanOutResult(sent: 0, queued: pending.count)
    }

    var sent = 0
    deliveries: for rows in Self.grouped(pending, by: { [$0.ourGroupDid, $0.removedDid] }) {
      let ourGroupDid = rows[0].ourGroupDid
      let removedDid = rows[0].removedDid
      let gone = try await groupMemberStore.getMember(
        groupId: groupId,
        groupDid: groupMemberStore.currentDidOf(groupId: groupId, did: removedDid))
      let envelope = Self.envelope(
        type: .groupRemove, from: ourGroupDid, to: rows.map(\.recipientDid),
        body: GroupRemoveBody(
          groupId: groupId, did: removedDid,
          left: gone?.leftReason == GroupMemberLeftReason.left.rawValue
        ).encoded())
      // The removed member is told last: a phone that takes its removal as it arrives answers
      // everybody, and its leave must not overtake the removal on the way to another member
      func isRemoved(_ row: GroupRemoveOutboxRecord) -> Bool {
        KotlinText.equals(row.recipientDid, removedDid)
      }
      for row in rows.filter({ !isRemoved($0) }) + rows.filter(isRemoved) {
        try Task.checkCancellation()
        let viaMailbox = try await sentOnMailbox(
          envelope, from: ourGroupDid, to: row.recipientDid)
        if viaMailbox == false { continue }
        if viaMailbox == nil {
          // Packed through NaviaManager for the reason deliverQueuedRoster gives
          let packed: RoutedFrame
          do {
            packed = try await naviaManager.packRouted(
              envelope, from: ourGroupDid, to: row.recipientDid)
          } catch let cancellation as CancellationError {
            throw cancellation
          } catch {
            log.error("Failed to pack a group removal: \(errorTypeName(error))")
            continue
          }

          do {
            try await webSocketRepository.sendPaid(
              packed, with: payFunding, queued: rows.map(\.recipientDid))
          } catch let cancellation as CancellationError {
            throw cancellation
          } catch {
            log.warning("Socket refused a group removal: \(errorTypeName(error))")
            if !webSocketRepository.isConnected { break deliveries }
            continue
          }
          if try await !copyToDevices(envelope, from: ourGroupDid, root: row.recipientDid) {
            continue
          }
        }
        try await groupRemoveOutboxStore.remove(
          groupId: groupId, removedDid: removedDid, recipientDid: row.recipientDid)
        // The removed member has been told: nothing more is sent it, so its session and its mark go
        if KotlinText.equals(row.recipientDid, removedDid) {
          let removedDevices = try await devices.linkedOf(removedDid)
          await naviaRepository.ratchetPeersRemoved(
            ourGroupDid: ourGroupDid, memberDids: [removedDid] + removedDevices)
          await payFunding?.forgetMarks(of: [removedDid])
        }
        sent += 1
      }
    }

    if sent < pending.count {
      log.warning("Removal reached \(sent) of \(pending.count) queued member(s)")
    }
    return GroupFanOutResult(sent: sent, queued: pending.count - sent)
  }

  public func deleteKeysOfEndedMemberships(endedBefore: Int64) async -> AppResult<Int> {
    do {
      try Task.checkCancellation()
      var deleted = 0
      for membership in try await endedGroupMembershipStore.getWithKeysEndedBefore(
        endedBefore: endedBefore)
      {
        try Task.checkCancellation()
        let outcome: Bool
        do {
          outcome = try await rosterLock.withLock {
            try await deleteKeysIfNothingOwed(membership)
          }
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch is NaviaClosedError {
          // The app lock closed Navia: every DID after this one would fail the same way
          log.info("Navia is closed; the keys of ended memberships wait for a later pass")
          break
        } catch {
          // One DID whose keys cannot be deleted does not hold up the rest
          log.warning("Could not delete the keys of an ended membership: \(errorTypeName(error))")
          outcome = false
        }
        if outcome { deleted += 1 }
      }
      let forgotten = try await endedGroupMembershipStore.deleteSettledOfDeletedGroups()
      // A session kept for an admin whose own phone was never heard goes after its month
      for member in try await groupMemberStore.getLeftBefore(
        clock.currentTimeMillis - AppConstants.Group.keptSessionMaxAge.wholeMilliseconds)
      {
        try Task.checkCancellation()
        try await rosterLock.withLock {
          try await dropSessionOf(groupId: member.groupId, memberGroupDid: member.groupDid)
        }
      }
      // A removal nobody turned out to be the admin for
      try await groupPendingRemovalStore.deleteReceivedBefore(
        clock.currentTimeMillis - AppConstants.Group.pendingRemovalMaxAge.wholeMilliseconds)
      if deleted > 0 || forgotten > 0 {
        log.info(
          "Deleted the keys of \(deleted) ended membership(s); forgot \(forgotten) of deleted "
            + "groups")
      }
      return .success(deleted)
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Deleting the keys of ended memberships failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// Deletes the keys of `membership`'s group DID when nothing needs them any more. The caller
  /// holds `rosterLock`, so no delivery packs from the DID and no late accept queues a leave from
  /// it between the check and the deletion.
  ///
  /// The keys stay while a `group-leave` or a `group-remove` is still queued from the DID, while
  /// one of our member rows holds it, and while we are in the group again under another DID: a
  /// group we joined again keeps them until that membership ends too. They are recorded as deleted
  /// only after Navia removed them, so a crash in between deletes them again on the next pass.
  ///
  /// - Returns: whether the keys were deleted.
  private func deleteKeysIfNothingOwed(_ membership: EndedGroupMembershipRecord) async throws
    -> Bool
  {
    let did = membership.ourGroupDid
    if try await groupLeaveOutboxStore.hasQueuedFrom(ourGroupDid: did) { return false }
    if try await groupRemoveOutboxStore.hasQueuedFrom(ourGroupDid: did) { return false }
    if Self.containsText(try await groupMemberStore.getAllOurGroupDids(), did) { return false }
    if try await groupMemberStore.getSelfMember(groupId: membership.groupId) != nil { return false }

    try await naviaManager.removeDidKeysIfOpen(did)
    try await endedGroupMembershipStore.markKeysDeleted(
      ourGroupDid: did, deletedAt: clock.currentTimeMillis)
    return true
  }
}
