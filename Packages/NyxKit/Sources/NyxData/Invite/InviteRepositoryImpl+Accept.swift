import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// Accepting an invitation, and resuming the accepts that were not confirmed.
extension InviteRepositoryImpl {
  /// Accepts one invitation at a time, under the accept lock.
  ///
  /// The STEP 0 re-check reads the pending connection and STEP 8 burns it, so two accepts of the
  /// same nonce running side by side would both pass the check and both send an INVITE-ACCEPT
  /// and create a conversation. Under the lock the second one sees the burned nonce and is
  /// rejected with `InvitationRejectionReason.unknownNonce`, or lands on the conversation the
  /// first one committed.
  ///
  /// The lock spans the mediator's confirmation of the INVITE-ACCEPT
  /// (`WebSocketRepository.sendRoutedAndConfirm(_:timeoutMs:)`): at most `AppConstants.WebSocket.sendWaitForAuth`
  /// for the socket plus `AppConstants.WebSocket.sendConfirmTimeout` for the confirmation, plus
  /// two Navia packs. Its callers are the accept prompt, one invitation at a time, and
  /// `resumeUnconfirmedAccepts` after each authenticated connect and after each accept left
  /// unfinished, its INVITE-ACCEPT possibly out, on a socket that stays up
  /// (`unconfirmedAccepts`). A second accept of the same nonce waits, then either sees the
  /// burned nonce or, when the first went unconfirmed, runs as the retry it is. The
  /// pending-index sweep also takes this lock, and skips rather than waits.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled; nothing irreversible is then
  ///   left half done that a retry does not finish.
  public func acceptInvitation(_ request: AcceptInvitationRequest) async throws
    -> AcceptInvitationResult
  {
    try await withAcceptLock {
      let result = try await acceptInvitationLocked(request, .onDemand)
      if case .success = result { await dropAnsweredInvitations(request.inviteId) }
      return result
    }
  }

  /// The nonce is answered or burned, so no scan of its QR code is offered again. Best effort: the
  /// accept or the deletion has committed, so a failure here must not report it as failed, and a
  /// row left behind meets the pending connection's deletion and is refused when the user taps
  /// it.
  func dropAnsweredInvitations(_ inviteId: String) async {
    do {
      _ = try await pendingInvitationStore.deleteByInviteId(inviteId)
    } catch {
      log.warning("Could not drop the answered invitations (\(errorTypeName(error)))")
    }
  }

  /// Finishes each accept recorded by `recordAcceptInFlight` and still on its pending connection,
  /// as `acceptInvitation` does and under the same lock. Reads the pending index like
  /// `pendingInviteDids`, so it writes nothing but what an accept writes. Logs counts only. Each
  /// accept it commits is handed to `onCommitted` right away, the way the prompt's caller learns
  /// of its own: that conversation has just gone active.
  ///
  /// A recorded accept is finished for `AppConstants.Invite.unconfirmedAcceptTTL` from when it was
  /// recorded (`PendingConnection.hasLiveAccept(now:)`), past its record's own time: the scanner
  /// went live the moment the INVITE-ACCEPT reached it, whatever this device saw of that.
  ///
  /// This runs in the background, on each authenticated connection, and the app lock closes Navia
  /// on its way to the login screen. So it returns at once while the socket is not connected,
  /// since nothing could be confirmed, and every Navia call it makes runs on an open Navia only:
  /// the reads of the index and the records, the INVITE-ACCEPT's pack and the writes that commit
  /// it. A pass whose own Navia call
  /// finds Navia closed stops there. It writes nothing more and sends no retry cue
  /// (`unconfirmedAccepts`); every accept it had not finished stays recorded as it was, for the
  /// next authenticated connection. A confirmation that finds Navia closed reads as an
  /// unconfirmed send (`AckResult.notConnected`): that cues one more pass, which stops at its
  /// first Navia read. One that Navia closed on after its conversation went ACTIVE is finished
  /// then without a second send.
  public func resumeUnconfirmedAccepts(
    from mailboxDid: String? = nil,
    onCommitted: @escaping @Sendable (_ conversationId: String) -> Void
  ) async throws -> Int {
    // With the mode on the accepts of mailboxes go on their own links, so the main socket's state
    // does not stop the pass
    if !webSocketRepository.isConnected, mailboxes?.anonymity.isOn != true { return 0 }

    var committed = 0
    do {
      let now = clock.currentTimeMillis
      var unconfirmed: [(nonce: String, pending: PendingConnection)] = []
      for entry in try await possiblyLiveIndexEntries(now: now, .openOnly) {
        guard case .success(let pending?) = try await readPendingConnection(entry.nonce, .openOnly),
          pending.hasLiveAccept(now: now),
          mailboxDid.map({ KotlinText.equals($0, pending.myPairwiseDid) }) ?? true
        else { continue }
        // A pass over every accept leaves those of mailboxes to each one's own link-up
        if mailboxDid == nil, let mailboxes, mailboxes.anonymity.isOn,
          try await mailboxes.wire.carries(pending.myPairwiseDid)
        {
          continue
        }
        unconfirmed.append((entry.nonce, pending))
      }
      if unconfirmed.isEmpty { return 0 }

      for (entryNonce, pending) in unconfirmed {
        let request = AcceptInvitationRequest(
          inviteId: entryNonce,
          senderDid: pending.acceptedSenderDid ?? "",
          senderName: pending.acceptedSenderName ?? "",
          receiverDid: pending.myPairwiseDid)
        let result = try await withAcceptLock {
          try await acceptInvitationLocked(request, .openOnly)
        }
        if case .success(let conversationId) = result {
          committed += 1
          // Before the next accept's first suspension, so a cancellation there cannot lose this
          // one.
          onCommitted(conversationId)
        }
      }
      let message = "Resumed \(committed) of \(unconfirmed.count) unconfirmed invite accept(s)"
      if committed == unconfirmed.count { log.info(message) } else { log.warning(message) }
    } catch is NaviaClosedError {
      log.info("Navia is closed - unconfirmed invite accepts left for the next connection")
    }
    return committed
  }

  /// Runs `body` holding the accept lock, counted in `acceptLockWaiterCount` until it holds it.
  func withAcceptLock<T>(_ body: () async throws -> T) async throws -> T {
    try await Self.holding(acceptLock, countedIn: acceptLockWaiters, body)
  }

  /// Runs `body` holding the index lock, counted in `indexLockWaiterCount` until it holds it.
  func withIndexLock<T>(_ body: () async throws -> T) async throws -> T {
    try await Self.holding(indexLock, countedIn: indexLockWaiters, body)
  }

  /// Runs `body` holding `lock`, counted in `waiters` until it holds it.
  private static func holding<T>(
    _ lock: AsyncLock, countedIn waiters: OSAllocatedUnfairLock<Int>,
    _ body: () async throws -> T
  ) async throws -> T {
    waiters.withLock { $0 += 1 }
    do {
      try await lock.lock()
    } catch {
      waiters.withLock { $0 -= 1 }
      throw error
    }
    waiters.withLock { $0 -= 1 }
    defer { lock.unlock() }
    return try await body()
  }

  /// One accept, under the accept lock, with every Navia call it makes going through `mode`.
  ///
  /// Through `.openOnly` a closed Navia ends it with `NaviaClosedError`, thrown on to the caller
  /// rather than returned as a failure: whatever it had not done yet stays undone, and no retry
  /// cue goes out.
  private func acceptInvitationLocked(
    _ request: AcceptInvitationRequest, _ mode: NaviaMode
  ) async throws -> AcceptInvitationResult {
    // Set once the INVITE-ACCEPT may be out. From then on the scanner may be live on it, so
    // every way this accept ends unfinished asks for a retry (unconfirmedAccepts): on a socket
    // that stays up, the next connect can be hours away.
    var mayBeOut = false
    do {
      return try await acceptSteps(request, mode, mayBeOut: &mayBeOut)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch let closed as NaviaClosedError {
      // Only `.openOnly` throws it: the app lock or a logout closed Navia under the resume. No
      // retry cue, since the next authenticated connection resumes this accept anyway.
      throw closed
    } catch {
      flowLog.error("Failed to accept invitation (\(errorTypeName(error)))")
      if mayBeOut { cueUnconfirmedAccept() }
      return .failed(message: "Failed to accept the invitation: \(errorTypeName(error))")
    }
  }

  /// The steps of `acceptInvitationLocked`, which handles what they throw.
  private func acceptSteps(
    _ request: AcceptInvitationRequest, _ mode: NaviaMode, mayBeOut: inout Bool
  ) async throws -> AcceptInvitationResult {
    flowLog.info("ACCEPTING INVITATION")

    // STEP 0: Re-check the invitation against the pending connection we minted.
    // ProcessIncomingInvitationUseCase already rejected unsolicited INVITEs, but accepting is the
    // irreversible step, so it re-verifies rather than trusting its caller.
    var stored: PendingConnection?
    if case .success(let read) = try await readPendingConnection(request.inviteId, mode) {
      stored = read
    }
    guard let pending = stored else {
      // The accept may have been committed since the prompt showed this invitation, by
      // resumeUnconfirmedAccepts after a reconnect. Accepting it again is the same accept.
      if let conversationId = try await committedAcceptFor(request) {
        flowLog.info("Invitation already accepted - its conversation exists")
        return .success(conversationId: conversationId)
      }
      flowLog.warning("Refusing accept - no pending connection for this nonce")
      return .rejected(reason: .unknownNonce)
    }
    if !pending.matchesInvitedDid(request.receiverDid) {
      flowLog.warning("Refusing accept - invitation addressed to an unexpected DID")
      return .rejected(reason: .didMismatch)
    }
    // The record's own time, or, once an accept of this sender is recorded, the time that accept has
    // to be finished: the scanner may be live on it past the record's time.
    if pending.isExpiredFor(request.senderDid, now: clock.currentTimeMillis) {
      flowLog.warning("Refusing accept - pending connection expired")
      return .rejected(reason: .expired)
    }
    if pending.isAcceptedForAnotherSender(request.senderDid) {
      // The first scan's accept may be live on the scanner already; activating this one too
      // would pair us with a DID the scanner no longer uses.
      flowLog.warning("Refusing accept - this code was already answered for another scan")
      return .rejected(reason: .anotherScanAccepted)
    }
    // A word code answers its first requester alone, and no one once declined: the check of the
    // INVITE is made again here, as two INVITEs may have been judged before either was recorded
    if pending.isCode {
      if pending.declined {
        flowLog.warning("Refusing accept - the code was declined")
        return .rejected(reason: .codeDeclined)
      }
      if pending.requestedBy != request.senderDid {
        flowLog.warning("Refusing accept - the code was requested by another sender")
        return .rejected(reason: .codeAnotherRequest)
      }
    }

    // An accept the mediator confirmed and that went ACTIVE, but whose nonce was never burned
    // (the process died in between), needs no second INVITE-ACCEPT. The process may have died
    // before the contact was stored, so that is done again first.
    if let conversationId = try await committedAcceptFor(request) {
      flowLog.info("Invitation already accepted - burning its nonce")
      try await storeContact(conversationId, request)
      let kept = try await foldParkedMerge(
        nonce: request.inviteId, conversationId: conversationId, mode)
      await newContactRings?.contactActive(conversationId: kept)
      await payFunding?.keepInviteMark(of: request.receiverDid)
      _ = try await removePendingConnection(request.inviteId, mode)
      return .success(conversationId: kept)
    }

    // STEP 1: The pairwise DID from the INVITE's `to`: the DID we generated for the QR code
    let myPairwiseDid = request.receiverDid
    flowLog.debug("Using my pairwise DID from the INVITE")

    // STEP 2: The user's profile, for the name
    guard let myName = try await userRepository.getCurrentUser()?.displayName else {
      flowLog.error("No user profile found")
      return .failed(message: "No user profile found")
    }

    // The accept cannot go without the mediator: with no connection it says so now, before
    // anything is packed, instead of after the wait a send gets
    let onMailbox = try await mailboxes?.wire.carries(request.receiverDid) ?? false
    if !onMailbox { await bringUpMainSocket() }
    if !onMailbox,
      !(try await webSocketRepository.awaitConnected(
        timeoutMs: AppConstants.WebSocket.networkActionGrace.wholeMilliseconds))
    {
      flowLog.error("WebSocket not connected - invitation left acceptable")
      return .needsConnection
    }

    // STEP 3: Pack the INVITE-ACCEPT. What this attempt claims, and what it verifies at STEP 6,
    // comes from the one record read at STEP 0.
    flowLog.info("SENDING INVITE-ACCEPT MESSAGE...")
    let shown = !pending.exported
    var acceptMessage = JSONObject()
    acceptMessage.put("id", newID())
    acceptMessage.put("type", DIDCommType.inviteAccept.rawValue)
    acceptMessage.put("from", myPairwiseDid)
    acceptMessage.put("to", JSONArray([request.senderDid]))
    // The nonce is the invite's id; "ime" means "name" in Serbian
    var acceptBody = InviteBody(nonce: request.inviteId, name: myName).encoded()
    // The code never left the screen it was shown on, so whoever scanned it with a camera was in
    // front of it
    if shown { acceptBody.put(InviteVerificationBody.fieldShown, true) }
    if let pair = pending.pairSecret { acceptBody.put(InviteVerificationBody.fieldPair, pair) }
    // A word code's owner names its contacts here, as a QR code's owner does in a blob beside
    // the code: the requester recognises the owner from this set
    if pending.isCode {
      let real = try await contactVerification.knownTags(
        codeDid: myPairwiseDid, nonce: request.inviteId)
      acceptBody.put(
        InviteVerificationBody.fieldKnown, Base64Url.encode(KnownTags.build(real)))
    }
    acceptMessage.put("body", acceptBody)
    let acceptText = Self.text(of: acceptMessage)

    let senderDid = request.senderDid
    var routedAccept: RoutedFrame?
    if !onMailbox {
      switch try await pack(acceptText, from: myPairwiseDid, to: senderDid, mode) {
      case .success(let packed):
        routedAccept = packed
      case .error(let error):
        let errorType = errorTypeName(error)
        flowLog.error("Failed to pack INVITE-ACCEPT (\(errorType))")
        return .failed(message: "Failed to pack the INVITE-ACCEPT: \(errorType)")
      case .loading:
        flowLog.error("Unexpected pack result")
        return .failed(message: "Unexpected pack result")
      }

      // A send inside a reconnect window waits for the socket, like every other user-driven send.
      if !(try await webSocketRepository.awaitConnected(
        timeoutMs: AppConstants.WebSocket.sendWaitForAuth.wholeMilliseconds))
      {
        flowLog.error("WebSocket not connected - invitation left acceptable")
        return .failed(message: "WebSocket not connected")
      }
    }

    // STEP 4: Record the accept before anything leaves, so an unconfirmed one survives an
    // Ignore and a process death, and finish it later from that record.
    guard
      let conversationId = try await recordAcceptInFlight(
        request, pending: pending, myName: myName, mode)
    else {
      return .failed(message: "Could not record the accept")
    }

    // STEP 5: Nothing is committed until the mediator confirms it handled the INVITE-ACCEPT. A
    // frame queued on a socket that then dropped never reaches the scanner; committing anyway
    // would leave this side ACTIVE with the nonce burned while the scanner stayed PENDING for
    // good, its hidden row catching every message we send. Unconfirmed, the hidden row, the
    // record and the nonce stay: the user can accept again, and resumeUnconfirmedAccepts sends it
    // again after the next authenticated connect. The scanner applies an accept once, so a
    // repeat that did get through changes nothing.
    flowLog.info("SENDING INVITE-ACCEPT, AWAITING THE MEDIATOR...")
    mayBeOut = true
    let timeoutMs = AppConstants.WebSocket.sendConfirmTimeout.wholeMilliseconds
    let sent: AckResult
    if let routedAccept {
      sent = try await webSocketRepository.sendPaidAndConfirm(
        routedAccept, timeoutMs: timeoutMs, with: payFunding)
    } else {
      sent =
        try await mailboxes?.send(
          acceptText, from: myPairwiseDid, to: senderDid, openNavia: mode.opensNavia)
        ?? .notConnected
    }
    var requesterGone = false
    if case .nacked(.gone, _) = sent { requesterGone = true }
    if requesterGone, try await endAcceptToNobody(request, conversationId: conversationId, mode) {
      flowLog.warning("Refusing accept - nothing receives on the requester's DID any more")
      return .rejected(reason: .requesterGone)
    }
    let unconfirmed: String? =
      switch sent {
      case .acked: nil
      // A requester that is gone but was reached before has the chat, so it is ours too
      case .nacked(.gone, _): nil
      // update_required included: the accept stays recorded and goes again once the app is current
      case .nacked, .unpaidAgain: "refused by the mediator"
      case .timedOut: "no answer in time"
      case .notConnected: "socket not ready"
      case .failed: "connection lost"
      }
    if let unconfirmed {
      flowLog.warning(
        "INVITE-ACCEPT not confirmed by the mediator (\(unconfirmed)) - kept for a retry")
      cueUnconfirmedAccept()
      return .failed(message: "INVITE-ACCEPT not confirmed by the mediator")
    }
    flowLog.info("INVITE-ACCEPT HANDLED BY THE MEDIATOR")

    // STEP 6: The conversation goes ACTIVE (visible), once. A row already ACTIVE counts.
    var activated =
      if shown {
        // Verified by the same write that makes the row visible
        try await contactVerification.activateShownInvite(conversationId: conversationId)
      } else {
        try await messageRepository.updateConversationStatusWithLock(
          conversationId: conversationId, expectedStatus: .pending, newStatus: .active)
      }
    if !activated {
      activated = try await messageRepository.getConversationById(conversationId)?.status == .active
    }
    if !activated {
      // Deliberately leaves the record and nonce intact: the retry finds or creates the row
      // again, and burning the nonce here would strand an accept the scanner has.
      flowLog.error("Confirmed INVITE-ACCEPT, but its conversation could not be activated")
      cueUnconfirmedAccept()
      return .failed(message: "Could not activate the conversation")
    }
    flowLog.info("CONVERSATION ACTIVE")

    // STEP 7: Record the person we just paired with, so they appear in Contacts.
    try await storeContact(conversationId, request)

    // STEP 8: Burn the nonce, and the accept recorded with it, so the same QR code cannot be
    // replayed against us.
    // A contact-merge that came before the row was active is done now, before the record that
    // holds it is burned.
    let kept = try await foldParkedMerge(
      nonce: request.inviteId, conversationId: conversationId, mode)
    await newContactRings?.contactActive(conversationId: kept)
    await payFunding?.keepInviteMark(of: request.receiverDid)
    _ = try await removePendingConnection(request.inviteId, mode)
    if !pending.isCode {
      await dropKnownTags(did: request.receiverDid, nonce: request.inviteId)
    }

    flowLog.info("INVITATION ACCEPTED SUCCESSFULLY!")
    onFirstCommit(kept)
    return .success(conversationId: kept)
  }

  /// Ends the accept of `request`, whose sender's DID the mediator does not know: no retry can reach
  /// it. The code is spent with it, unless another scan of the code still waits for an answer.
  ///
  /// - Returns: false when an earlier send of this accept did reach the sender, which wrote back or
  ///   asked to merge the chat before it left; nothing is ended then.
  private func endAcceptToNobody(
    _ request: AcceptInvitationRequest, conversationId: String, _ mode: NaviaMode
  ) async throws -> Bool {
    guard case .success(let read) = try await readPendingConnection(request.inviteId, mode),
      var pending = read, pending.mergeInto == nil,
      try await messageRepository.removeEmptyPendingDirect(conversationId)
    else { return false }

    _ = try await pendingInvitationStore.delete(
      inviteId: request.inviteId, senderDid: request.senderDid)
    if try await pendingInvitationStore.getAll().contains(where: {
      Self.same($0.inviteId, request.inviteId)
    }) {
      pending.acceptedSenderDid = nil
      pending.acceptedSenderName = nil
      pending.acceptedAt = nil
      _ = try await update(
        request.inviteId, value: Self.serializePendingConnection(pending), mode)
      return true
    }
    _ = try await removePendingConnection(request.inviteId, mode)
    if !pending.isCode { await dropKnownTags(did: pending.myPairwiseDid, nonce: request.inviteId) }
    await withdraw(pending.myPairwiseDid)
    return true
  }

  /// Makes an accept that is about to go out durable, before it is sent:
  ///  - The sender on the pending-connection record (`PendingConnection.acceptedSenderDid`), with
  ///    the time (`PendingConnection.acceptedAt`). `resumeUnconfirmedAccepts` finishes the accept
  ///    from it, and it keeps the nonce from being answered for another scan of the same QR code.
  ///  - A hidden PENDING DIRECT conversation with the sender, reused by a retry. The scanner goes
  ///    ACTIVE the moment the INVITE-ACCEPT reaches it and may write at once. Its messages are
  ///    filed in this row (routing falls back to a PENDING row) instead of being dropped for want
  ///    of a conversation, and they show once the row goes ACTIVE.
  ///
  /// The record is written first. The two live in different stores with no shared transaction,
  /// and in this order whatever stops between them leaves nothing behind: a record without its
  /// row gets the row from the next attempt, which the resume makes. The other order could leave
  /// a hidden row that no record points at.
  ///
  /// - Returns: the conversation's id, or nil when the record could not be updated; nothing is
  ///   written or sent then.
  private func recordAcceptInFlight(
    _ request: AcceptInvitationRequest, pending: PendingConnection, myName: String,
    _ mode: NaviaMode
  ) async throws -> String? {
    if !Self.same(pending.acceptedSenderDid, request.senderDid) {
      var marked = pending
      marked.acceptedSenderDid = request.senderDid
      marked.acceptedSenderName = request.senderName
      marked.acceptedAt = clock.currentTimeMillis
      let stored = try await update(
        request.inviteId, value: Self.serializePendingConnection(marked), mode)
      guard case .success = stored else {
        flowLog.error("Could not record the accept - nothing sent")
        return nil
      }
    }

    let candidates = try await messageRepository.findPendingDirectConversations(
      peerDid: request.senderDid)
    if let existing = candidates.first(where: {
      Self.same(Self.ownDid(of: $0), request.receiverDid)
    }) {
      return existing.id
    }
    return try await messageRepository.createConversation(
      pendingAcceptConversation(request, myName: myName, pairSecret: pending.pairSecret)
    ).id
  }

  /// Records the person an accept paired us with, so they appear in Contacts. Idempotent.
  ///
  /// Best effort: a contact row is a convenience, and losing it must not turn an accepted,
  /// already announced connection into a failure the user is asked to retry.
  private func storeContact(_ conversationId: String, _ request: AcceptInvitationRequest)
    async throws
  {
    do {
      try await contactRepository.upsertDirectContact(
        conversationId: conversationId, peerDid: request.senderDid,
        displayName: request.senderName)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      flowLog.warning("Could not store the new contact (\(errorTypeName(error)))")
    }
  }

  /// The conversation an earlier accept of `request` already committed: DIRECT, ACTIVE, with the
  /// INVITE's sender as peer and the invited pairwise DID as ours. Nil when there is none.
  private func committedAcceptFor(_ request: AcceptInvitationRequest) async throws -> String? {
    guard
      let conversation = try await messageRepository.findConversationByParticipantDid(
        request.senderDid),
      conversation.type == .direct,
      conversation.status == .active,
      Self.same(Self.ownDid(of: conversation), request.receiverDid),
      Self.same(
        conversation.participants.first(where: { !$0.isCurrentUser })?.userId, request.senderDid)
    else { return nil }
    return conversation.id
  }

  /// The hidden PENDING DIRECT conversation `recordAcceptInFlight` creates for `request`.
  private func pendingAcceptConversation(
    _ request: AcceptInvitationRequest, myName: String, pairSecret: String?
  ) -> Conversation {
    let currentTime = clock.currentTimeMillis
    return Conversation(
      id: newID(),
      name: nil,
      participants: [
        Participant(
          userId: request.senderDid, displayName: request.senderName, avatarUrl: nil,
          role: .member, joinedAt: currentTime, isCurrentUser: false),
        Participant(
          userId: request.receiverDid, displayName: myName, avatarUrl: nil, role: .member,
          joinedAt: currentTime, isCurrentUser: true),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: currentTime,
      updatedAt: currentTime,
      type: .direct,
      // Hidden until the mediator confirms the accept
      status: .pending,
      avatarUrl: nil,
      pairSecret: pairSecret)
  }

  /// The DID we speak as in `conversation`: the current user's participant's.
  private static func ownDid(of conversation: Conversation) -> String? {
    conversation.participants.first(where: { $0.isCurrentUser })?.userId
  }

  /// Kotlin's `a == b` for an optional text against a text: by code units, and never for nil.
  private static func same(_ a: String?, _ b: String) -> Bool {
    a.map { KotlinText.equals($0, b) } ?? false
  }
}
