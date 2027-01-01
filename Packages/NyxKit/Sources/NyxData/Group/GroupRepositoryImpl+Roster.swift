import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// The member list: applying a roster that arrived and queueing ours for the members.
extension GroupRepositoryImpl {
  public func updateGroupMembers(
    groupId: String, senderGroupDid: String, members: [GroupMember], receivedAt: Int64?, own: Bool
  ) async -> AppResult<Void> {
    do {
      try Task.checkCancellation()
      log.info("Updating group members: \(members.count) member(s)")

      // The checks share the transaction with the writes they guard, as an accept's do: our leave,
      // or a removal of us, can commit while this roster waits for the lock, and a roster checked
      // before it would write the members back into a group we are no longer in. rosterLock keeps
      // a delivery that is mid-flight from removing a row this queues.
      let outcome = try await rosterLock.withLock {
        try await applyMemberRoster(
          groupId: groupId, senderGroupDid: senderGroupDid, members: members,
          receivedAt: receivedAt, own: own)
      }
      let applied: RosterApplied
      switch outcome {
      case .notOurGroup:
        log.warning("Ignoring member update for a group we are not a member of")
        return .error(GroupFailure.notGroupMember.appError)
      case .unknownSender:
        log.warning("Ignoring member update: the sender is not a known member of this group")
        return .error(GroupFailure.senderNotGroupMember.appError)
      case .applied(let rosterApplied):
        applied = rosterApplied
      }
      log.info("Group members updated successfully")
      // A new member needs an Olm session with us: the one with the smaller group DID asks for it
      await naviaRepository.ratchetPeersAdded(
        ourGroupDid: applied.ourGroupDid, memberDids: applied.added)
      // What the roster left owed goes out now; whatever does not waits for the reconnect sweep
      if applied.rosterOwed {
        _ = try await deliverRoster(groupId: groupId) {
          .success(GroupFanOutResult(sent: 0, queued: 0))
        }
      }
      if applied.removalsOwed { _ = try await deliverRemove(groupId: groupId) }
      // A kept removal of us closed the group: the DID's closing advertise, then the leave owed
      // to the members who joined through us, as after any removal of us
      if let closedGroupDid = applied.closedGroupDid {
        mediatorAuthAdvertiser.advertiseLater(closedGroupDid)
      }
      if applied.leaveOwed { _ = try await deliverLeave(groupId: groupId) }
      // The group is closed for us: its DID's marks are not renewed any more
      if let closedGroupDid = applied.closedGroupDid {
        await payFunding?.forgetMarks(of: [closedGroupDid])
      }
      return .success(())
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Failed to update group members: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// Checks a roster and writes it to the member table, then mirrors it onto the conversation.
  ///
  /// Two checks gate the write, read in its transaction, so a leave or a removal of us that
  /// commits before it leaves nothing for the roster to write into:
  /// - our own membership row is the proof that this group is ours. Without it the roster is for a
  ///   group we never joined, or one we left or were removed from, and acting on it would let any
  ///   peer materialise a group conversation on this device, or name its members in a closed one;
  /// - the sender has to be somebody we already count as a member, other than us, who has not
  ///   left. A roster is the mechanism by which new DIDs become valid message senders, so accepting
  ///   one from an unknown DID would let anyone who learns a group id write themselves into the
  ///   group. With `own` it is the list our main device sent the group, and the sender is our own
  ///   row.
  ///
  /// Naming rules, all of them narrow on purpose (a roster is broadcast by one member but
  /// describes everybody):
  /// - our own row is never touched; the sender's copy of our name is a stale echo of what we
  ///   told them, and `addedAt` is our join time;
  /// - a member we already know keeps the name we have, except the sender, who may rename
  ///   themselves;
  /// - a blank name never overwrites a name we already hold.
  ///
  /// A member who left is never brought back. The "already known" check reads
  /// `GroupMemberStore.getMember(groupId:groupDid:)`, which sees their tombstone, so the entry is
  /// skipped like any known member; and the insert is IGNORE, so even a write would leave
  /// `left_at` in place. A stale roster from somebody who has not received the `group-leave` yet
  /// therefore does not undo it.
  ///
  /// A new entry whose DID this device already holds outside this group is skipped; the rest of
  /// the roster still applies. The DIDs held outside the group are read once for the whole roster
  /// (`didsClaimedOutside`), on its first new entry: the roster is built by a peer, and a query per
  /// entry inside this transaction would let one frame hold the write lock for as long as its
  /// length allows. Only the first `AppConstants.Group.maxRosterEntries` entries are applied.
  ///
  /// The member writes and the participant mirror run in one transaction so a failure halfway
  /// through cannot leave the conversation naming a roster the member table disagrees with.
  ///
  /// The roster also names the group's creator, the entry marked `"admin": true`
  /// (`docs/protocols/groups.md`, "Leaving and removal"). It is recorded on our row only when that
  /// row records no creator yet (`fillCreatorFromRoster`). Once it is, the members who joined
  /// through our invites are queued for our roster, which now marks the creator too: their invite
  /// came from us, so ours is the one roster they take the creator from, and the creator spreads
  /// down the invite tree of a group joined before it was recorded.
  ///
  /// When we created the group, every new member is queued for each removal we made in it
  /// (`queueOurRemovalsFor`): the roster comes from a member who may not have applied them yet and
  /// still lists the members we removed.
  ///
  /// Once the creator is recorded, the removals kept while it was unknown are settled
  /// (`settlePendingRemovals`), after the roster's members are written and mirrored: a member the
  /// roster adds and a kept removal names ends up a tombstone, as if the removal had arrived last.
  /// One that removes us closes the group, and the participant list keeps the names it has.
  ///
  /// A member the roster adds after our own entry gets a "joined" line, once the settled removals
  /// have left them current: the roster lists members in the order the sender saw them join, so
  /// those before our entry were in the group before us. The order is part of the protocol and a
  /// roster is never re-sorted.
  ///
  /// The caller holds `rosterLock`.
  private func applyMemberRoster(
    groupId: String,
    senderGroupDid: String,
    members: [GroupMember],
    receivedAt: Int64?,
    own: Bool
  ) async throws -> RosterOutcome {
    try await transaction {
      guard let ourRow = try await groupMemberStore.getSelfMember(groupId: groupId) else {
        return .notOurGroup
      }
      guard
        let sender = try await groupMemberStore.getMember(
          groupId: groupId, groupDid: senderGroupDid),
        sender.isSelf == own, sender.leftAt == nil
      else { return .unknownSender }

      let ourGroupDid = ourRow.groupDid
      let entries: [GroupMember]
      if members.count > AppConstants.Group.maxRosterEntries {
        log.warning("Roster has more entries than a group can hold; the excess is dropped")
        entries = Array(members.prefix(AppConstants.Group.maxRosterEntries))
      } else {
        entries = members
      }

      let now = clock.currentTimeMillis
      var claimedOutside: Set<CodeUnitKey>?
      var skipped = 0
      var added: [String] = []
      var joinedAfterUs: [String] = []
      var seenSelf = false

      for member in entries {
        if KotlinText.equals(member.groupDid, ourGroupDid) {
          seenSelf = true
          continue
        }

        if let known = try await groupMemberStore.getMember(
          groupId: groupId, groupDid: member.groupDid)
        {
          // The sender is a current member (checked above, in this transaction), so a rename
          // never lands on a tombstone. A member who sent a profile frame has a revisioned
          // name, which a roster no longer overrides
          let renamesSelf = KotlinText.equals(member.groupDid, senderGroupDid)
          if renamesSelf && known.nameRev == 0 && !AndroidText.isBlank(member.name) {
            try await groupMemberStore.updateMemberName(
              groupId: groupId, groupDid: member.groupDid, displayName: member.name)
          }
          continue
        }

        let claimed: Set<CodeUnitKey>
        if let claimedOutside {
          claimed = claimedOutside
        } else {
          claimed = try await didsClaimedOutside(groupId: groupId)
          claimedOutside = claimed
        }
        let full = try await isFull(groupId)
        if claimed.contains(CodeUnitKey(member.groupDid)) || full {
          skipped += 1
        } else {
          try await groupMemberStore.insertMember(
            GroupMapper.toMemberEntity(member, groupId: groupId, isSelf: false, addedAt: now))
          // No row held the DID a moment ago, so this insert wrote one; a DID the roster repeats
          // is already known by its second entry
          added.append(member.groupDid)
          if seenSelf { joinedAfterUs.append(member.groupDid) }
          log.debug("Added new member")
        }
      }

      if skipped > 0 {
        log.warning(
          "Skipped \(skipped) roster entry(ies) whose group DID is already in use on this device")
      }

      let creatorRecorded = try await fillCreatorFromRoster(
        groupId: groupId, ourRow: ourRow, senderGroupDid: senderGroupDid, entries: entries)
      var rosterOwed = false
      if creatorRecorded {
        rosterOwed = try await queueRosterForOurInvitees(
          groupId: groupId, ourGroupDid: ourGroupDid, queuedAt: now)
      }
      let removalsOwed =
        try await queueOurRemovalsFor(
          groupId: groupId, ourRow: ourRow, newMemberDids: added, queuedAt: now) > 0
      // A member who joined through somebody else has not been told the group's name; one our main
      // device listed has
      if !added.isEmpty, !own {
        try await controlOutbox?().oweGroupInfo(groupId: groupId, memberDids: added)
      }

      // Mirror the roster onto the conversation so the chat screen can name senders
      try await updateConversationParticipants(groupId: groupId)

      // The admin this roster names, or a member it adds, may already be named by a leave applied
      // before it
      var closedBy = try await resolveAdmin(groupId: groupId, at: now, lineAt: receivedAt ?? now)
      if closedBy == nil, creatorRecorded {
        closedBy = try await settlePendingRemovals(groupId: groupId, at: now)
      }
      for did in joinedAfterUs {
        guard let row = try await groupMemberStore.getMember(groupId: groupId, groupDid: did),
          row.leftAt == nil
        else { continue }
        try await writeMemberLine(
          groupId: groupId, event: .joined, memberDid: did, byDid: nil, at: receivedAt ?? now)
      }
      return .applied(
        RosterApplied(
          ourGroupDid: ourGroupDid, added: added,
          // A closed group owes no roster: its queue went with it
          rosterOwed: rosterOwed && closedBy == nil,
          removalsOwed: removalsOwed,
          closedGroupDid: closedBy?.closedGroupDid,
          leaveOwed: closedBy?.leaveOwed == true))
    }
  }

  /// How `applyMemberRoster` ended. Only `applied` wrote anything: `notOurGroup` found no member
  /// row of ours for the group, and `unknownSender` found the sender no current member other than
  /// us.
  private enum RosterOutcome {
    case notOurGroup, unknownSender
    case applied(RosterApplied)
  }

  /// What `applyMemberRoster` left owed: our roster for our invitees, removals for new members,
  /// and, when a kept removal of us closed the group, the group DID it closed and whether a leave
  /// is queued from it. Its description names no DID.
  private struct RosterApplied: CustomStringConvertible {
    let ourGroupDid: String
    let added: [String]
    let rosterOwed: Bool
    let removalsOwed: Bool
    var closedGroupDid: String?
    var leaveOwed = false

    var description: String {
      "RosterApplied(rosterOwed=\(rosterOwed), removalsOwed=\(removalsOwed), "
        + "closed=\(closedGroupDid != nil), leaveOwed=\(leaveOwed))"
    }
  }

  /// Records the creator a roster names on `ourRow`, inside `applyMemberRoster`'s transaction.
  ///
  /// The creator decides who may be removed, so a roster names it only where the invite would
  /// have: when the roster comes from the member whose invite we accepted (`ourRow`'s
  /// `added_by_did`), the one whose invite would have carried `admin_did`. That covers an invite
  /// from an older client, or from an inviter who did not know the creator yet, and a group joined
  /// before the creator was recorded at all. A creator already recorded is replaced only by their
  /// own leave (`resolveAdmin`), and the entry has to name exactly one member of the group other
  /// than us, here or gone by leaving.
  ///
  /// - Returns: whether the creator was recorded now.
  private func fillCreatorFromRoster(
    groupId: String,
    ourRow: GroupMemberRecord,
    senderGroupDid: String,
    entries: [GroupMember]
  ) async throws -> Bool {
    guard ourRow.adminDid == nil, let addedByDid = ourRow.addedByDid,
      KotlinText.equals(addedByDid, senderGroupDid)
    else { return false }
    let creatorDids = distinctTexts(entries.filter(\.isAdmin).map(\.groupDid))
    guard creatorDids.count == 1 else { return false }
    let creatorDid = creatorDids[0]
    guard let creator = try await groupMemberStore.getMember(groupId: groupId, groupDid: creatorDid)
    else { return false }
    // One who has left since is recorded too: their leave may name who took over (`resolveAdmin`)
    if creator.isSelf
      || (creator.leftAt != nil && creator.leftReason != GroupMemberLeftReason.left.rawValue)
    {
      return false
    }
    if try await groupMemberStore.fillAdminDid(groupId: groupId, adminDid: creatorDid) == 0 {
      return false
    }
    log.info("Recorded the group's creator from the roster of the member we joined through")
    return true
  }

  /// Queues our roster for the current members who joined through our invites in `groupId`,
  /// inside the transaction that recorded the creator (`fillCreatorFromRoster`). The caller holds
  /// `rosterLock`.
  ///
  /// - Returns: whether anybody was queued.
  private func queueRosterForOurInvitees(groupId: String, ourGroupDid: String, queuedAt: Int64)
    async throws -> Bool
  {
    let invitees = try await groupMemberStore.getOtherMemberDidsAddedBy(
      groupId: groupId, addedByDid: ourGroupDid)
    if invitees.isEmpty { return false }
    try await groupRosterOutboxStore.enqueue(
      invitees.map {
        GroupRosterOutboxRecord(groupId: groupId, recipientDid: $0, queuedAt: queuedAt)
      })
    log.info(
      "Queued our roster for \(invitees.count) member(s) who joined through us, to name the "
        + "creator")
    return true
  }

  public func broadcastMemberList(groupId: String) async -> AppResult<GroupFanOutResult> {
    await reportingCancellation {
      try await self.deliverRoster(groupId: groupId) {
        .error(GroupFailure.notGroupMember.appError)
      }
    }
  }

  public func getGroupsWithPendingRoster() async throws -> [String] {
    try await groupRosterOutboxStore.getGroupsWithQueuedRoster()
  }

  public func resendPendingRoster(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await reportingCancellation {
      try await self.deliverRoster(groupId: groupId, from: ourDid, sweeping: ourDid == nil) {
        .success(GroupFanOutResult(sent: 0, queued: 0))
      }
    }
  }

  /// Works through `groupId`'s roster outbox under `rosterLock`.
  ///
  /// A group without our own member row (the conversation was deleted) keeps no queue: its rows
  /// are dropped and `whenNotMember` decides what the caller reports.
  ///
  /// - Throws: `CancellationError` only.
  private func deliverRoster(
    groupId: String,
    from ourDid: String? = nil,
    sweeping: Bool = false,
    whenNotMember: () -> AppResult<GroupFanOutResult>
  ) async throws -> AppResult<GroupFanOutResult> {
    do {
      try Task.checkCancellation()
      let delivered = try await rosterLock.withLock { () -> AppResult<GroupFanOutResult> in
        guard let ourGroupDid = try await groupMemberStore.getOurGroupDid(groupId: groupId) else {
          let dropped = try await groupRosterOutboxStore.clearGroup(groupId: groupId)
          if dropped > 0 {
            log.info("Dropped \(dropped) queued roster frame(s) for a group we are no longer in")
          }
          return whenNotMember()
        }
        if await leftToItsMailbox(ourGroupDid, sweeping: sweeping) {
          return .success(GroupFanOutResult(sent: 0, queued: 0))
        }
        if let ourDid, ourDid != ourGroupDid {
          return .success(GroupFanOutResult(sent: 0, queued: 0))
        }
        return .success(try await deliverQueuedRoster(groupId: groupId, ourGroupDid: ourGroupDid))
      }
      if let sent = delivered.value?.sent, sent > 0 { await sync?.flushChat(groupId) }
      return delivered
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.error("Roster delivery failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// Queues the roster for every other member of `groupId`.
  ///
  /// The caller holds `rosterLock` and runs this inside the transaction that changed the
  /// membership, so the member row and the roster obligation commit together.
  func queueRoster(groupId: String, queuedAt: Int64) async throws {
    let recipients = try await groupMemberStore.getOtherMemberDids(groupId: groupId)
    if recipients.isEmpty { return }

    try await groupRosterOutboxStore.enqueue(
      recipients.map {
        GroupRosterOutboxRecord(groupId: groupId, recipientDid: $0, queuedAt: queuedAt)
      })
  }

  /// Sends the group's current roster to every member still queued for it. The caller holds
  /// `rosterLock`.
  ///
  /// - The roster is built from the member table now, not from the moment the row was queued, so
  ///   a recipient who waited through several accepts gets one roster naming everybody.
  /// - Every delivery carries a fresh message id. Receivers dedupe on `id`, so a newer roster
  ///   under an id they already processed would be dropped as a duplicate.
  /// - A queued recipient who is no longer a member leaves the queue unsent.
  /// - A row a `GroupCatchUp` queued for later waits for its time.
  /// - A row is removed only after its frame has been ACKed by the mediator. A failed pack or a
  ///   refused frame keeps that recipient queued; a connection lost mid-pass keeps the rest.
  ///
  /// "Sent" means the mediator ACKed the frame, the same meaning a chat message's SENT has. A NACK
  /// or no answer keeps the recipient queued, and the receiver does not confirm the roster.
  private func deliverQueuedRoster(groupId: String, ourGroupDid: String) async throws
    -> GroupFanOutResult
  {
    let members = try await groupMemberStore.getMembersForGroupSnapshot(groupId: groupId)
    let otherMemberDids = members.filter { !$0.isSelf }.map(\.groupDid)

    let stillMembers = Set(otherMemberDids.map(CodeUnitKey.init))
    let now = clock.currentTimeMillis
    let forLater = Set(
      try await groupRosterOutboxStore.getAllQueued()
        .filter { $0.groupId == groupId && GroupCatchUp.isForLater($0.queuedAt, now: now) }
        .map { CodeUnitKey($0.recipientDid) })
    var pending: [String] = []
    for recipientDid in try await groupRosterOutboxStore.getQueuedRecipients(groupId: groupId)
    where !forLater.contains(CodeUnitKey(recipientDid)) {
      if stillMembers.contains(CodeUnitKey(recipientDid)) {
        pending.append(recipientDid)
      } else {
        try await groupRosterOutboxStore.remove(groupId: groupId, recipientDid: recipientDid)
      }
    }

    if pending.isEmpty { return GroupFanOutResult(sent: 0, queued: 0) }

    if !webSocketRepository.isConnected, try await usesMainSocket(ourGroupDid) {
      log.warning("Socket not connected; roster stays queued for \(pending.count) member(s)")
      return GroupFanOutResult(sent: 0, queued: pending.count)
    }

    let envelope = Self.rosterEnvelope(
      groupId: groupId, ourGroupDid: ourGroupDid, members: members,
      recipientDids: otherMemberDids,
      creatorDid: try await groupMemberStore.getAdminDid(groupId: groupId))

    var sent = 0
    for recipientDid in pending {
      try Task.checkCancellation()
      let viaMailbox = try await sentOnMailbox(envelope, from: ourGroupDid, to: recipientDid)
      if viaMailbox == false { continue }
      if viaMailbox == nil {
        // Packed through NaviaManager rather than NaviaRepository: the repository folds every
        // error, cancellation included, into an AppError, and a cancelled sweep would then read as a
        // pack failure and cost the group its retry budget.
        let packed: RoutedFrame
        do {
          packed = try await naviaManager.packRouted(envelope, from: ourGroupDid, to: recipientDid)
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          log.error("Failed to pack member list: \(errorTypeName(error))")
          continue
        }

        do {
          try await webSocketRepository.sendPaid(packed, with: payFunding, queued: pending)
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          log.warning("Socket refused the member list: \(errorTypeName(error))")
          // A dropped connection fails every recipient after this one for the same reason, so they
          // stay queued for the next connection instead of being tried here.
          if !webSocketRepository.isConnected { break }
          continue
        }
        if try await !copyToDevices(envelope, from: ourGroupDid, root: recipientDid) { continue }
      }
      // Queued before the first row goes: a pass that is cut off after it would owe the linked
      // devices nothing
      if sent == 0 { await sync?.rosterSent(groupId: groupId, envelope: envelope) }
      try await groupRosterOutboxStore.remove(groupId: groupId, recipientDid: recipientDid)
      sent += 1
    }

    if sent < pending.count {
      log.warning("Roster reached \(sent) of \(pending.count) queued member(s)")
    }
    return GroupFanOutResult(sent: sent, queued: pending.count - sent)
  }

  /// The `group-members` envelope: every member's name and group DID, addressed to every other
  /// member, the group's creator marked `"admin": true` when we know who it is
  /// (`docs/protocols/groups.md`, E4.1b). Each call mints a fresh message id.
  private static func rosterEnvelope(
    groupId: String,
    ourGroupDid: String,
    members: [GroupMemberRecord],
    recipientDids: [String],
    creatorDid: String?
  ) -> String {
    let entries = members.map { member in
      GroupRosterEntry(
        name: member.displayName, groupDid: member.groupDid,
        isAdmin: creatorDid.map { KotlinText.equals(member.groupDid, $0) } ?? false)
    }
    return envelope(
      type: .groupMembers, from: ourGroupDid, to: recipientDids,
      body: GroupMembersBody(groupId: groupId, members: entries).encoded())
  }
}
