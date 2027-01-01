import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// A member leaving a group, and our own leave.
extension GroupRepositoryImpl {
  public func recordMemberLeft(
    groupId: String, memberGroupDid: String, receivedAt: Int64?, successorDid: String?,
    fromLinkedDevice: Bool
  ) async -> AppResult<GroupLeaveOutcome> {
    do {
      try Task.checkCancellation()
      let leftAt = clock.currentTimeMillis
      // The checks share the transaction with the writes they guard, as an accept's do.
      // rosterLock keeps a delivery that is mid-flight from sending a roster built before the
      // tombstone, or to the member whose queued rows this removes.
      let (outcome, closed) = try await rosterLock.withLock {
        try await transaction { () async throws -> (GroupLeaveOutcome, RemovalApplied?) in
          let lineAt = receivedAt ?? leftAt
          let outcome = try await applyMemberLeave(
            groupId: groupId, memberGroupDid: memberGroupDid, leftAt: leftAt, lineAt: lineAt,
            keepAdminSession: fromLinkedDevice)
          guard outcome == .left || outcome == .alreadyLeft else { return (outcome, nil) }
          // Their own phone is heard once: a leave of theirs that names nobody is kept as their
          // own name, so that no later frame names anybody. Where only a linked device was heard,
          // the phone has as long as its session is kept
          if !fromLinkedDevice {
            try await groupMemberStore.nameSuccessor(
              groupId: groupId, groupDid: memberGroupDid, named: successorDid ?? memberGroupDid,
              leftSince: leftAt - AppConstants.Group.keptSessionMaxAge.wholeMilliseconds)
          }
          let closed = try await resolveAdmin(groupId: groupId, at: leftAt, lineAt: lineAt)
          // Their own phone has been heard: nothing of theirs is left to open
          if outcome == .alreadyLeft && !fromLinkedDevice {
            try await dropSessionOfOneWhoLeft(groupId: groupId, memberGroupDid: memberGroupDid)
          }
          return (outcome, closed)
        }
      }
      try await finishClosing(groupId: groupId, closed: closed)
      return .success(outcome)
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Recording a group-leave failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  public func recordInviteRefused(groupId: String, senderGroupDid: String) async -> AppResult<Bool>
  {
    do {
      try Task.checkCancellation()
      let refusedAt = clock.currentTimeMillis
      let closed = try await rosterLock.withLock {
        try await transaction { () async throws -> String? in
          guard
            let ourDid = try await ourDidWhereNeverTakenIn(
              groupId: groupId, senderGroupDid: senderGroupDid)
          else { return nil }
          _ = try await closeGroupWeWereRemovedFrom(
            groupId: groupId, ourGroupDid: ourDid, reason: .notTakenIn, removedAt: refusedAt)
          return ourDid
        }
      }
      // As after a removal of us: nothing receives on that DID any more
      if let closed {
        mediatorAuthAdvertiser.advertiseLater(closed)
        await endGroupDid(closed, memberDids: [])
      }
      return .success(closed != nil)
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Recording a group-refused failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// Our group DID in `groupId` when a `group-refused` from `senderGroupDid` closes it
  /// (`docs/protocols/groups.md`, "A refused accept"), else nil: `senderGroupDid` is who invited
  /// us, the invite named somebody else as the group's creator, this device holds no row for that
  /// creator, and the only other current member is the sender, so no roster ever came. Runs inside
  /// `recordInviteRefused`'s transaction.
  private func ourDidWhereNeverTakenIn(groupId: String, senderGroupDid: String) async throws
    -> String?
  {
    guard let us = try await groupMemberStore.getSelfMember(groupId: groupId),
      let creator = us.adminDid, let addedBy = us.addedByDid,
      KotlinText.equals(addedBy, senderGroupDid),
      try await groupMemberStore.getMember(groupId: groupId, groupDid: creator) == nil
    else { return nil }
    let others = try await groupMemberStore.getOtherMemberDids(groupId: groupId)
    guard others.count == 1, KotlinText.equals(others[0], senderGroupDid) else { return nil }
    return us.groupDid
  }

  /// The body of `recordMemberLeft`'s transaction for any other leave. The caller holds
  /// `rosterLock`.
  ///
  /// The member's row stays as a tombstone rather than being deleted: the DID-occupancy checks
  /// keep counting it, a roster cannot add it back, and its name still signs old messages.
  private func applyMemberLeave(
    groupId: String, memberGroupDid: String, leftAt: Int64, lineAt: Int64, keepAdminSession: Bool
  ) async throws -> GroupLeaveOutcome {
    if try await groupMemberStore.getSelfMember(groupId: groupId) == nil { return .notOurGroup }
    if Self.containsText(try await groupMemberStore.getAllOurGroupDids(), memberGroupDid) {
      return .ourOwnDid
    }

    guard
      let member = try await groupMemberStore.getMember(groupId: groupId, groupDid: memberGroupDid)
    else { return .unknownMember }
    if member.isSelf { return .ourOwnDid }
    if member.leftAt != nil { return .alreadyLeft }

    // A linked device of the admin cannot say who takes over: the session stays for the word of
    // their own phone
    var keepSession = false
    if keepAdminSession,
      let admin = try await groupMemberStore.getAdminDid(groupId: groupId)
    {
      let current = try await groupMemberStore.currentDidOf(groupId: groupId, did: admin)
      keepSession = KotlinText.equals(current, memberGroupDid)
    }
    try await tombstoneMember(
      groupId: groupId, memberGroupDid: memberGroupDid, at: leftAt, reason: .left,
      keepSession: keepSession)
    try await writeMemberLine(
      groupId: groupId, event: .left, memberDid: memberGroupDid, byDid: nil, at: lineAt)
    return .left
  }

  /// Writes the system line for a change to the group's members, inside the caller's transaction.
  /// A group without a conversation row gets none: the message's foreign key would fail, the
  /// transaction would roll back, and the frame would be redelivered for good. The line leaves the
  /// conversation's time, its unread count and its notifications alone.
  func writeMemberLine(
    groupId: String, event: MemberEvent, memberDid: String, byDid: String?, at: Int64
  ) async throws {
    guard try await conversationStore.getConversationById(groupId) != nil else { return }
    try await messageStore.insertNewMessage(
      MessageControlOps.systemLine(
        conversationId: groupId,
        content: SystemLineCodec.memberContent(event: event, memberDid: memberDid, byDid: byDid),
        at: at))
  }

  /// Turns a current member's row into a tombstone for `reason`, rewrites the conversation's
  /// participants from the members who remain, drops the member's rows from the roster outbox and,
  /// unless `keepSession`, the member's Olm session. Runs inside the caller's transaction, under
  /// `rosterLock`.
  ///
  /// The creator's own removal keeps the session: the removed member is still owed the
  /// `group-remove` that tells it, and that frame needs a session to be packed. It goes once the
  /// mediator has taken that frame (`deliverQueuedRemove(groupId:)`). A leave of the admin from a
  /// linked device keeps it too (`applyMemberLeave`).
  func tombstoneMember(
    groupId: String, memberGroupDid: String, at: Int64, reason: GroupMemberLeftReason,
    keepSession: Bool = false
  ) async throws {
    try await groupMemberStore.markLeft(
      groupId: groupId, groupDid: memberGroupDid, leftAt: at, reason: reason.rawValue)
    try await updateConversationParticipants(groupId: groupId)
    try await groupRosterOutboxStore.remove(groupId: groupId, recipientDid: memberGroupDid)
    if !keepSession { try await dropSessionOf(groupId: groupId, memberGroupDid: memberGroupDid) }
  }

  public func leaveGroup(groupId: String, eraseMine: Bool, heard: HeardAction?, successor: String?)
    async -> AppResult<GroupFanOutResult>
  {
    // A task of its own, which the caller's cancellation does not reach (Android's
    // NonCancellable): the user confirmed the leave, and once it commits, its closing advertise
    // and first delivery have to follow. The caller is the chat screen's task, and the delivery
    // can wait on rosterLock behind a reconnect sweep; a screen closed in that wait would
    // otherwise cancel both, and nothing sends that advertise later: the re-advertise pass lists
    // the DIDs of our member rows, and this one is gone. Everything in here is local work
    // (database, packing, handing frames to the socket), but for the few seconds a leave at Maximum
    // waits for the other devices of the account to be told first.
    await Task {
      self.leavesUnderWay.withLock { _ = $0.insert(groupId) }
      defer { self.leavesUnderWay.withLock { _ = $0.remove(groupId) } }
      return await self.reportingCancellation {
        do {
          return try await self.leaveAndTell(
            groupId: groupId, eraseMine: eraseMine, heard: heard, successor: successor)
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          self.log.error("Leaving a group failed: \(errorTypeName(error))")
          return .error(Self.appError(error))
        }
      }
    }.value
  }

  public func finishLeaves(from ourDid: String?) async {
    do {
      for leave in try await sync?.queuedLeaves() ?? [] {
        guard let joined = try await groupMemberStore.getSelfMember(groupId: leave.groupId),
          joined.addedAt <= leave.at,
          !leavesUnderWay.withLock({ $0.contains(leave.groupId) })
        else { continue }
        // A mailbox of its own is written only for itself, once its link is up
        if let ourDid {
          guard ourDid.utf8.elementsEqual(joined.groupDid.utf8) else { continue }
        } else if await isolated.isIsolated(joined.groupDid) {
          continue
        }
        // The pick goes on only while it could still be made: a leave that names one who cannot
        // take over is refused, here and at every retry
        var heir: String?
        if let successor = leave.successor,
          try await canHandTo(
            groupId: leave.groupId, successor: successor, heard: nil,
            mainDevice: try await devices?.isMain() ?? true)
        {
          heir = successor
        }
        _ = await leaveGroup(
          groupId: leave.groupId, eraseMine: leave.erase, heard: nil, successor: heir)
      }
    } catch {
      log.error("A leave that was cut off could not be finished: \(errorTypeName(error))")
    }
  }

  /// The body of `leaveGroup`: the leave's transaction, then its closing advertise and its first
  /// delivery.
  private func leaveAndTell(
    groupId: String, eraseMine: Bool, heard: HeardAction?, successor: String?
  ) async throws -> AppResult<GroupFanOutResult> {
    let leftAt = clock.currentTimeMillis
    let mainDevice = try await devices?.isMain() ?? true
    // A linked device hands no group on, and a leave from it would leave the group without an admin
    if heard == nil, !mainDevice, try await administersWithOthers(groupId: groupId) {
      return .error(GroupFailure.adminOnMainDevice.appError)
    }
    // The new DID's link is dialled before the leave picks the DIDs it goes from, and never inside
    // the transaction
    await groupMoves?().beforeLeave(groupId: groupId)
    // Asked before our other devices are told, so that they are not told of a leave that is then
    // refused, and again in the transaction
    if let successor,
      try await !canHandTo(
        groupId: groupId, successor: successor, heard: heard, mainDevice: mainDevice)
    {
      return .error(GroupFailure.successorUnavailable.appError)
    }
    if try await canLeave(groupId: groupId, heard: heard) {
      await sync?.leaving(groupId: groupId, erase: eraseMine, heard: heard, successor: successor)
    }
    // The checks share the transaction with the writes they guard, and rosterLock keeps an accept
    // or a roster delivery from working on the group's rows halfway through.
    let left = try await rosterLock.withLock {
      try await transaction {
        // One who left while we were telling our other devices takes over nothing: the leave goes
        // on without a name
        var heir: String?
        if let successor,
          try await canHandTo(
            groupId: groupId, successor: successor, heard: heard, mainDevice: mainDevice)
        {
          heir = successor
        }
        let left = try await applyOwnLeave(
          groupId: groupId, leftAt: leftAt, eraseMine: eraseMine, heard: heard, successor: heir,
          mainDevice: mainDevice)
        if left != nil {
          try await sync?.groupLeft(groupId: groupId, erase: eraseMine, heard: heard)
        }
        return left
      }
    }

    guard let left else {
      log.warning("Refusing to leave a group that is not an active group of ours")
      return .error(GroupFailure.notActiveGroup.appError)
    }

    log.info("Left a group; telling \(left.recipients) member(s)")
    // Nothing receives on the DID any more: the writer sends its one closing advertise, as a
    // delete does, right after the commit. It returns at once, and the frames below do not need
    // it.
    mediatorAuthAdvertiser.advertiseLater(left.ourGroupDid)
    for did in left.otherDids { mediatorAuthAdvertiser.advertiseLater(did) }
    // A held leave wakes by itself: it does not wait for the next connection
    for at in left.heldUntil { catchUps?.wakeAt(at) }
    // A removal we still owe goes first: a member who applies our leave before it no longer takes
    // a removal from us
    _ = try await deliverRemove(groupId: groupId)
    // The leave has committed whatever this delivery does: a failure here leaves the rows queued
    // for the reconnect sweep, which is what the outbox is for.
    let delivered = try await deliverLeave(groupId: groupId).value
    await sync?.flushChat(groupId)
    // Nothing is renewed for a group we are not in: its DIDs' marks are forgotten once the leave
    // had its chance to pay for itself
    await endGroupDid(left.ourGroupDid, memberDids: left.memberDids)
    for did in left.otherDids { await endGroupDid(did, memberDids: left.memberDids) }
    return .success(delivered ?? GroupFanOutResult(sent: 0, queued: left.recipients))
  }

  /// Whether we can leave `groupId`: only an ACTIVE group conversation for which we hold our own
  /// member row, and not by a leave another device of ours made (`heard`) before we joined, which
  /// was of an earlier membership.
  private func canLeave(groupId: String, heard: HeardAction?) async throws -> Bool {
    guard let conversation = try await conversationStore.getConversationById(groupId),
      conversation.type == ConversationType.group.rawValue,
      conversation.status == ConversationStatus.active.rawValue,
      let ourRow = try await groupMemberStore.getSelfMember(groupId: groupId)
    else { return false }
    return heard.map { $0.at >= ourRow.addedAt } ?? true
  }

  /// Whether our row of `groupId` says that we are its admin, and other members are in it.
  private func administersWithOthers(groupId: String) async throws -> Bool {
    guard let us = try await groupMemberStore.getSelfMember(groupId: groupId),
      let adminDid = us.adminDid, KotlinText.equals(adminDid, us.groupDid)
    else { return false }
    return try await !groupMemberStore.getOtherMemberDids(groupId: groupId).isEmpty
  }

  /// Whether our own leave of `groupId` may name `successor`: the person's own, on the main device,
  /// by the admin, naming a member who can take over.
  private func canHandTo(
    groupId: String, successor: String, heard: HeardAction?, mainDevice: Bool
  ) async throws -> Bool {
    guard heard == nil, mainDevice,
      let us = try await groupMemberStore.getSelfMember(groupId: groupId),
      let adminDid = us.adminDid, KotlinText.equals(adminDid, us.groupDid),
      let member = try await groupMemberStore.getMember(groupId: groupId, groupDid: successor)
    else { return false }
    return try await groupMemberStore.canTakeOver(
      groupId: groupId, ourGroupDid: us.groupDid, member: member)
  }

  /// What `applyOwnLeave` committed: the group DID we left from and how many members are owed the
  /// leave. Its description names no DID.
  private struct OwnLeave: CustomStringConvertible {
    let ourGroupDid: String
    let recipients: Int
    let memberDids: [String]
    /// The other DID of a group that was moving, which some members still know us by.
    let otherDids: [String]
    /// When the frames that may not leave yet are free to go.
    let heldUntil: Set<Int64>

    var description: String { "OwnLeave(recipients=\(recipients))" }
  }

  /// The body of `leaveGroup`'s transaction. The caller holds `rosterLock`.
  ///
  /// - `canLeave` is asked again here, since it was read outside the transaction.
  /// - The members owed the leave are read before their rows go: every current member other than
  ///   us. A member who already left has a tombstone and gets nothing.
  /// - The roster queue goes with the members it was for, and so do the answers we still owed to
  ///   invites into the group and the removals kept for a creator we never learned. Our invites
  ///   still waiting for an answer become CANCELLED: an accept that arrives later writes no member
  ///   into a group we are no longer in, and its accepter is owed the leave instead
  ///   (`recordInviteAccept`).
  /// - Every current member row of the group goes, ours included, so routing finds no group for
  ///   any of its DIDs and a message still sent to us there is dropped. The tombstones of members
  ///   who left before us stay: they still name those members' old messages, which the
  ///   participant list no longer does, and keep their DIDs spoken for on this device.
  /// - The conversation keeps its participant list: it is what still names the senders of the old
  ///   messages and marks ours as our own.
  /// - The membership is recorded as ended by our leave, with the group DID we left from, whose
  ///   keys are deleted once nothing is owed from it (`deleteKeysOfEndedMemberships`).
  /// - A removal we sent as the creator and still owe stays queued: it goes out ahead of the leave.
  /// - `eraseMine` marks every row, so that its frame carries `"erase": true` on every retry, and
  ///   `successor` likewise, for `"admin"`.
  /// - A linked device that leaves because its main device left a group the account administers holds
  ///   its frames (`AppConstants.Group.linkedAdminLeaveHold`).
  ///
  /// - Returns: nil when the group cannot be left, and nothing was written.
  private func applyOwnLeave(
    groupId: String, leftAt: Int64, eraseMine: Bool, heard: HeardAction?, successor: String?,
    mainDevice: Bool
  ) async throws -> OwnLeave? {
    guard try await canLeave(groupId: groupId, heard: heard),
      let ourGroupDid = try await groupMemberStore.getOurGroupDid(groupId: groupId)
    else { return nil }

    var hold: Int64 = 0
    if heard != nil, !mainDevice, try await administersWithOthers(groupId: groupId) {
      hold = AppConstants.Group.linkedAdminLeaveHold.wholeMilliseconds
    }
    let recipients = try await groupMemberStore.getOtherMemberDids(groupId: groupId)
    // A group that is moving has two DIDs of ours: each member is told from the one they know
    let routes =
      await groupMoves?().leaveRoutes(
        groupId: groupId, ourDid: ourGroupDid, recipients: recipients) ?? [:]
    let rows = recipients.flatMap { recipient in
      (routes[recipient] ?? [GroupLeaveRoute(did: ourGroupDid)]).map { route in
        GroupLeaveOutboxRecord(
          groupId: groupId, recipientDid: recipient, ourGroupDid: route.did, queuedAt: leftAt,
          erase: eraseMine, successorDid: successor)
      }
    }
    // A refusal still queued from a DID we leave from would go out in one frame with the leaves,
    // naming the members to somebody we never let in
    for did in Set(rows.map(\.ourGroupDid)).union([ourGroupDid]) {
      try await groupLeaveOutboxStore.dropQueued(ourGroupDid: did, before: .max)
    }
    if !rows.isEmpty { try await groupLeaveOutboxStore.enqueue(rows) }
    // The frames of a DID that waits behind the first one leave minutes later
    var delays: [String: Int64] = [:]
    for row in rows where hold > 0 { delays[row.ourGroupDid] = hold }
    for route in routes.values.joined() where route.delay > 0 {
      delays[route.did] = hold + route.delay
    }
    for (did, delay) in delays {
      try await groupLeaveOutboxStore.setDelay(
        groupId: groupId, ourGroupDid: did, notBefore: leftAt + delay)
    }

    let otherDids = Set(rows.map(\.ourGroupDid)).subtracting([ourGroupDid]).sorted()
    for did in [ourGroupDid] + otherDids {
      try await recordEndedMembership(
        groupId: groupId, ourGroupDid: did, reason: .left, endedAt: leftAt)
    }
    try await clearGroupQueuesAndMembers(groupId: groupId)
    return OwnLeave(
      ourGroupDid: ourGroupDid, recipients: recipients.count, memberDids: recipients,
      otherDids: otherDids, heldUntil: Set(delays.values.map { leftAt + $0 }))
  }

  public func getGroupsWithPendingLeave() async throws -> [String] {
    try await groupLeaveOutboxStore.getGroupsWithQueuedLeave()
  }

  public func getPendingLeaveDids(groupId: String) async throws -> [String] {
    distinctTexts(try await groupLeaveOutboxStore.getQueued(groupId: groupId).map(\.ourGroupDid))
  }

  public func resendPendingLeave(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await reportingCancellation {
      try await self.deliverLeave(groupId: groupId, from: ourDid, sweeping: ourDid == nil)
    }
  }

  /// Works through `groupId`'s leave outbox under `rosterLock`.
  ///
  /// - Throws: `CancellationError` only.
  func deliverLeave(groupId: String, from ourDid: String? = nil, sweeping: Bool = false)
    async throws -> AppResult<GroupFanOutResult>
  {
    do {
      try Task.checkCancellation()
      return .success(
        try await rosterLock.withLock {
          try await deliverQueuedLeave(groupId: groupId, from: ourDid, sweeping: sweeping)
        })
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.error("Leave delivery failed: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  /// Sends `group-leave` to every member still queued for `groupId`. The caller holds
  /// `rosterLock`.
  ///
  /// - Each row carries the group DID we left from, which is what the frame is sent from: our
  ///   member row is gone. One envelope per such DID per delivery, addressed to every member it is
  ///   still owed to, under a fresh message id; a second leave at a member who already applied one
  ///   changes nothing there.
  /// - A row is removed only after its frame has been ACKed by the mediator. A failed pack or a
  ///   refused frame keeps that recipient queued; a connection lost mid-pass keeps the rest.
  ///
  /// "Sent" means the mediator ACKed the frame, as for the roster. The receiver does not confirm a
  /// leave.
  ///
  /// Only the members owed the leave when our membership ended share an envelope: their rows were
  /// queued at the moment recorded for it (`applyOwnLeave`, `closeGroupWeWereRemovedFrom`). Every
  /// other row answers an accept, and goes in an envelope that names its recipient alone, so that
  /// somebody who never was a member learns of none: a `group-leave` for one that came after the
  /// end (`recordInviteAccept`), and `group-refused` for one we refused (`queueRefusal`), which is
  /// sent from a DID whose membership has not ended. That DID is one we are still in the group
  /// under, and is not given up.
  private func deliverQueuedLeave(groupId: String, from ourDid: String?, sweeping: Bool)
    async throws -> GroupFanOutResult
  {
    let all = try await groupLeaveOutboxStore.getQueued(groupId: groupId)
      .filter { ourDid == nil || $0.ourGroupDid == ourDid }
    // A leave from the second DID of a moving group waits minutes behind the first's
    let due = try await groupLeaveOutboxStore.getDue(
      groupId: groupId, now: clock.currentTimeMillis
    ).filter { ourDid == nil || $0.ourGroupDid == ourDid }
    let held = all.count - due.count
    var pending: [GroupLeaveOutboxRecord] = []
    for row in due {
      if await !leftToItsMailbox(row.ourGroupDid, sweeping: sweeping) { pending.append(row) }
    }
    if pending.isEmpty { return GroupFanOutResult(sent: 0, queued: all.count, held: held) }

    if !webSocketRepository.isConnected, try await anyUsesMainSocket(pending.map(\.ourGroupDid)) {
      log.warning("Socket not connected; leave stays queued for \(all.count) member(s)")
      return GroupFanOutResult(sent: 0, queued: all.count, held: held)
    }

    let left = try await groupMemberStore.getSelfMember(groupId: groupId) == nil
    var endedAt: [String: Int64] = [:]
    for did in Set(pending.map(\.ourGroupDid)) {
      endedAt[did] = try await endedGroupMembershipStore.endedAt(ourGroupDid: did)
    }
    var members: [GroupLeaveOutboxRecord] = []
    var others: [GroupLeaveOutboxRecord] = []
    for row in pending {
      if row.queuedAt == endedAt[row.ourGroupDid] {
        members.append(row)
      } else {
        others.append(row)
      }
    }
    var sent = 0
    // One envelope per DID of ours, per erase flag and per next admin named: a recipient owed both a
    // plain leave and an erasing one gets each, and the receiver applies the leave once. The next
    // admin is told first
    func isNext(_ row: GroupLeaveOutboxRecord) -> Bool {
      row.successorDid.map { KotlinText.equals($0, row.recipientDid) } ?? false
    }
    let nextFirst = members.filter(isNext) + members.filter { !isNext($0) }
    let envelopes =
      Self.grouped(nextFirst, by: { [$0.ourGroupDid, "\($0.erase)", $0.successorDid ?? ""] })
      + others.map { [$0] }
    deliveries: for rows in envelopes {
      let ourGroupDid = rows[0].ourGroupDid
      let refused = endedAt[ourGroupDid] == nil
      let envelope = Self.envelope(
        type: refused ? .groupRefused : .groupLeave, from: ourGroupDid,
        to: rows.map(\.recipientDid),
        body: GroupLeaveBody(
          groupId: groupId, erase: rows[0].erase, admin: refused ? nil : rows[0].successorDid
        ).encoded())
      for row in rows {
        try Task.checkCancellation()
        let viaMailbox = try await sentOnMailbox(
          envelope, from: ourGroupDid, to: row.recipientDid)
        if viaMailbox == false { continue }
        if viaMailbox == nil {
          // Packed through NaviaManager for the reason deliverQueuedRoster gives: a cancelled sweep
          // must not read as a pack failure.
          let packed: RoutedFrame
          do {
            packed = try await naviaManager.packRouted(
              envelope, from: ourGroupDid, to: row.recipientDid)
          } catch let cancellation as CancellationError {
            throw cancellation
          } catch {
            log.error("Failed to pack a group leave: \(errorTypeName(error))")
            continue
          }

          do {
            try await webSocketRepository.sendPaid(
              packed, with: payFunding, queued: rows.map(\.recipientDid))
          } catch let cancellation as CancellationError {
            throw cancellation
          } catch {
            log.warning("Socket refused a group leave: \(errorTypeName(error))")
            // A dropped connection fails every recipient after this one for the same reason, so
            // they stay queued for the next connection.
            if !webSocketRepository.isConnected { break deliveries }
            continue
          }
          if try await !copyToDevices(envelope, from: ourGroupDid, root: row.recipientDid) {
            continue
          }
        }
        try await groupLeaveOutboxStore.remove(
          groupId: groupId, ourGroupDid: ourGroupDid, recipientDid: row.recipientDid)
        // Out of the group: a mark this frame was paid with is not to be renewed
        if left { await payFunding?.forgetMarks(of: [row.recipientDid]) }
        sent += 1
      }
    }

    if sent < all.count {
      log.warning("Leave reached \(sent) of \(all.count) queued frame(s)")
    }
    // A DID with nothing left queued is over: its mailbox closes now
    for did in endedAt.keys {
      await endGroupDid(
        did, memberDids: pending.filter { $0.ourGroupDid == did }.map(\.recipientDid))
    }
    return GroupFanOutResult(sent: sent, queued: all.count - sent, held: held)
  }
}
