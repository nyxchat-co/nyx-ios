import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// An organisation's accept of a whistle, and the rebind of its thread.
extension WhistleRepositoryImpl {
  /// What the transaction of an accept found and did, for the work after its commit.
  private enum AcceptOutcome {
    case noConversation
    case collision
    /// The engine refused the bundle: nothing was written.
    case bundleRefused
    /// The source closed the whistle while it was pending: an accept never reopens it.
    case closedLocally
    case alreadyActive(conversationId: String)
    case bound(conversationId: String, isMuted: Bool, isHidden: Bool)
  }

  /// Handles `navia-whistle/2.0/accept` (`docs/protocols/whistles.md`, "Handshake messages").
  ///
  /// The accept comes from the opener DID the open was addressed to and names the thread DID in
  /// `body.thread_did`. Five things have to line up before the organisation participant is
  /// rebound: the sender has to be the pending record's opener DID, the nonce has to name a
  /// pending record, the record's organisation has to match `body.org_id`, the message has to be
  /// addressed to that record's whistle DID, and `thread_did` has to be a well-formed `did:peer:2`
  /// (`PeerDID`) that neither of the server's DIDs, nor the record's own two, nor a DID this device
  /// already knows. Any mismatch is dropped without logging an identifier: a failed hijack attempt
  /// must not leave the DIDs it guessed in a log. A `1.0` accept has another type and reaches no
  /// handler.
  ///
  /// The rebind is the load-bearing step. Incoming chat messages route by sender DID, so until the
  /// organisation participant carries the per-thread DID, thread traffic matches nothing.
  ///
  /// The rebind, the status, the auto reply and what the accept says the organisation takes from
  /// the source, its `features` and `attachments` members (`docs/protocols/attachments.md`), commit
  /// in one transaction with the status read inside it, so a failure in any of them leaves the
  /// whistle pending on the opener DID for the accept's redelivery to apply whole, and a source
  /// closing the whistle at the same time is never overwritten. After the commit the queue
  /// (`MessageRepository.flushWhistleQueue`) leaves for the thread DID, and the pending record is
  /// deleted last: an accept redelivered after a crash finds the whistle pending, and redoes
  /// everything, or active, and only deletes the record.
  public func handleWhistleAccept(messageJson: String) async throws -> WhistleInboundResult {
    do {
      // Pending records hold a pairwise DID each, and nothing else revisits them. Opening a
      // whistle is not a frequent enough event to be the only sweep point: a source who opens one
      // whistle and never another would keep that record for the life of the install.
      try await sweepExpiredPendingWhistles()

      let message = try JSONObject(parsing: messageJson)
      guard let senderDid = message.optNonEmptyString(Self.fieldFrom) else {
        return dropAccept("no sender")
      }
      guard let recipient = message.optJSONArray(Self.fieldTo)?.optNonEmptyString(0) else {
        return dropAccept("no recipient")
      }
      // The auto reply is stored under this id, so it has to meet `docs/protocols/whistles.md`,
      // "Transport: one socket over Tor per whistle"; one that does not counts as missing. The
      // socket's dispatch already drops such a message; this covers a raw frame that reaches the
      // handler past that gate.
      guard let acceptId = message.optNonEmptyString(Self.fieldID),
        MessageIdRule.isValid(acceptId)
      else { return dropAccept("no usable id") }
      guard let body = message.optJSONObject(Self.fieldBody) else { return dropAccept("no body") }
      guard let accept = WhistleAcceptBody.decode(.object(body)) else {
        return dropAccept("no nonce or organisation")
      }
      let nonce = accept.nonce
      let orgId = accept.orgId

      // A store that cannot be read is not an unknown nonce: the failure is thrown, so the inbound
      // journal keeps the accept and it is not settled unjudged.
      guard let pending = try await readPendingWhistle(nonce, failOnUnreadable: true) else {
        return dropAccept("unknown nonce")
      }
      if !KotlinText.equals(pending.orgId, orgId) { return dropAccept("organisation mismatch") }
      if !KotlinText.equals(pending.whistleDid, recipient) {
        return dropAccept("recipient mismatch")
      }
      // Only the opener DID this whistle was opened to may accept it. Anyone else who learned the
      // whistle DID and the nonce could otherwise name a thread DID of their own.
      if !KotlinText.equals(pending.openerDid, senderDid) { return dropAccept("sender mismatch") }

      guard let threadDid = accept.threadDid else { return dropAccept("no thread did") }
      if !PeerDID.isWellFormed(threadDid) { return dropAccept("bad thread did") }
      // The server's own DIDs carry control traffic, never a thread. The pending record's own two
      // DIDs are rejected outright too: a thread DID equal to the whistle DID would make the
      // source its own correspondent; one equal to the public opener DID would put thread traffic
      // back on the DID every whistle to that organisation shares, which is exactly what the
      // rebind exists to get away from.
      let isServer = try await isServerDid(threadDid)
      if isServer || KotlinText.equals(threadDid, pending.whistleDid)
        || KotlinText.equals(threadDid, pending.openerDid)
      {
        return dropAccept("did already in use")
      }

      // The thread's keys: from here on every message to the thread DID is an Olm message
      guard let bundle = accept.bundle else { return dropAccept("no ratchet bundle") }

      let outcome = try await transaction { () async throws -> AcceptOutcome in
        guard let conversation = try await resolveConversation(pending) else {
          return .noConversation
        }
        // The thread DID becomes a participant, and inbound messages route by sender DID. If it
        // already names a contact's pairwise DID, a group member DID, or another whistle's thread,
        // rebinding onto it would quietly divert that conversation's traffic here. An
        // organisation has no reason to pick a DID this device already knows, so a collision is
        // either a bug on their side or an attempt to capture a channel.
        if try await isDidAlreadyInUse(threadDid, exceptConversationId: conversation.id) {
          return .collision
        }
        // Before any write, the close below and the queue's flush: both send to the thread DID. A
        // redelivered accept finds the session and keeps it.
        let started = await naviaRepository.startRatchetSession(
          ourDid: pending.whistleDid, peerDid: threadDid, bundle: bundle)
        // A bundle the engine refuses is refused again on every redelivery: drop it once
        if case .error(.validationError) = started { return .bundleRefused }
        // A busy or full database says nothing of the accept: it is thrown as itself
        if case .error(let error) = started, let refusal = databaseRefusal(in: error) {
          throw refusal
        }
        guard case .success = started else { throw RatchetSessionNotStartedError() }
        switch conversation.status {
        case .closed: return .closedLocally
        case .active: return .alreadyActive(conversationId: conversation.id)
        case .pending: break
        }

        // What the accept says the organisation takes goes first, ahead of the rebind; a failure
        // here or in any later write rolls the whole step back
        try await whistleAttachments.storeFromAccept(
          conversationId: conversation.id, acceptBody: body)
        try await rebindOrganizationParticipant(conversation, threadDid)
        try await conversationStore.updateStatus(
          conversationId: conversation.id, status: ConversationStatus.active.rawValue)
        if let autoReply = accept.autoReply, !MessageText.isOverChatBudget(autoReply),
          try await messageStore.findBySenderAndWireId(senderDid: threadDid, wireId: acceptId)
            == nil
        {
          try await storeMessage(
            messageId: WireLimits.newID(), wireId: acceptId, conversationId: conversation.id,
            senderDid: threadDid,
            content: autoReply, status: .delivered,
            timestamp: InboundReceivedAt.timestampOf(message, now: clock.currentTimeMillis))
        }
        return .bound(
          conversationId: conversation.id, isMuted: conversation.isMuted,
          isHidden: conversation.isHidden)
      }

      switch outcome {
      case .noConversation:
        return dropAccept("no local conversation")
      case .collision:
        return dropAccept("did already in use")
      case .bundleRefused:
        return dropAccept("bundle refused")
      case .alreadyActive(let conversationId):
        // Redeliveries happen; an accept for a whistle that is already running is no second rebind
        // onto whatever DID arrived last. The first delivery may have committed and died before
        // its flush, and the record is what brings the redelivery here, so the queue is flushed
        // again (a row another attempt holds, or one already sent, is skipped) before the record
        // goes.
        log.debug("Whistle accept ignored, conversation is already active")
        try await flushQueue(conversationId)
        try await deletePendingWhistle(nonce)
        return .unchanged
      case .closedLocally:
        // Closed before the accept came: an accept must not reopen it. The pending record is
        // still here, so the source closed it while PENDING (an organisation's close removes the
        // record), and nothing has told the organisation. The accept names the thread now, so the
        // close goes there from the whistle DID.
        log.debug("Whistle accept for a locally closed whistle, closing the thread")
        if case .success = try await sendCloseTo(pending.whistleDid, threadDid, .sourceLeft) {
          try await deletePendingWhistle(nonce)
          whistleWire.retire(pending.whistleDid)
        }
        return .unchanged
      case .bound(let conversationId, let isMuted, let isHidden):
        // The thread DID is bound, so the queue (the first message and anything typed since) can
        // leave for it now, oldest first.
        try await flushQueue(conversationId)
        try await deletePendingWhistle(nonce)
        log.info("Whistle accepted")
        return .applied(isMuted: isMuted, isHidden: isHidden)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch is JSONError {
      return dropAccept("unreadable JSON")
    } catch {
      // Rethrown: the inbound journal keeps the frame PENDING and sends no ACK, and every step
      // above is safe to run again.
      log.error("Exception while handling a whistle accept: \(errorTypeName(error))")
      throw error
    }
  }

  /// Sends the whistle's queue to the thread DID. A failure leaves the rows SENDING or FAILED,
  /// which the outbox replays; the accept itself has been applied and its auto reply stored.
  private func flushQueue(_ conversationId: String) async throws {
    do {
      try await messageRepository.flushWhistleQueue(conversationId: conversationId)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.error("Could not flush the whistle queue: \(errorTypeName(error))")
    }
  }

  /// Handles `navia-whistle/2.0/thread-rebind` (`docs/protocols/whistles.md`, "Handshake
  /// messages"): the organisation's thread moves from its DID `F` to a new one `N`, with a bundle
  /// for a fresh ratchet lineage.
  ///
  /// Applied only when every check holds, and otherwise dropped before anything is written: the
  /// message came inside the ratchet (a bare one proves nothing about the session), `from` is the
  /// organisation participant of an `ACTIVE` whistle whose own participant is `to[0]`, `N` is a
  /// well-formed `did:peer:2` that is not our whistle DID, `F`, the organisation's directory DID
  /// or a server DID and that no other conversation or group member carries, and the bundle
  /// decodes. The directory DID is read from the cached directory and never fetched: a frame that
  /// arrives on a whistle's link must not make the phone call the mediator's host, so a directory
  /// that is not cached cannot name the opener DID and that one check passes then.
  ///
  /// Then, in one transaction: the ratchet pair `(whistle DID, F)` becomes `(whistle DID, N)` (a
  /// session from the bundle, the first frame and a resend owed), the thread is read again, the
  /// organisation's messages of the thread are filed under `N`, in `sender_id` and
  /// `wire_sender_id`, the quotes that name `F` name `N`, and the organisation participant points
  /// at `N`. The participant is the last write. A failure anywhere in it, or a thread that a
  /// close or another rebind changed since the checks, rolls the pair back to `(whistle DID, F)`
  /// and leaves the thread on `F` as it was, so the frame, which the journal keeps pending, runs
  /// again from the start; a replay after a commit is a no-op, since `F` is an unknown peer then.
  /// The new session is announced (`SessionReady`) only once the transaction is committed, so what
  /// the flush serves for it finds the thread on `N`. Once it is committed `F` is an unknown
  /// peer: a frame, an `init` or another rebind from it is dropped, and nothing answers it. No
  /// notification and no system line, and never `WhistleInboundResult.applied`.
  ///
  /// iOS has no whistle link to wake yet, so nothing makes the owed first frame leave at once; it
  /// leaves with the next flush of the outbox, which the session's `SessionReady` also nudges.
  public func handleWhistleRebind(messageJson: String) async throws -> WhistleInboundResult {
    do {
      let message = try JSONObject(parsing: messageJson)
      guard InboundChannel.isRatchet(message) else { return dropRebind("not inside the ratchet") }
      guard let oldDid = message.optNonEmptyString(Self.fieldFrom) else {
        return dropRebind("no sender")
      }
      guard let whistleDid = message.optJSONArray(Self.fieldTo)?.optNonEmptyString(0) else {
        return dropRebind("no recipient")
      }
      guard let rebind = WhistleRebindBody.decode(message.opt(Self.fieldBody)) else {
        return dropRebind("no body")
      }
      guard let newDid = rebind.threadDid else { return dropRebind("no thread did") }
      guard let bundle = rebind.bundle else { return dropRebind("no ratchet bundle") }

      guard let conversation = try await findThreadConversation(oldDid),
        let own = conversation.participants.first(where: \.isCurrentUser),
        let organisation = conversation.participants.first(where: { !$0.isCurrentUser }),
        conversation.status == .active,
        KotlinText.equals(own.userId, whistleDid),
        KotlinText.equals(organisation.userId, oldDid)
      else { return dropRebind("unknown thread") }

      if !PeerDID.isWellFormed(newDid) { return dropRebind("bad thread did") }
      // The same DIDs an accept refuses, and the old one: a thread DID that is one of ours, the
      // server's or the shared opener DID would put the thread's traffic where it does not belong
      let isServer = try await isServerDid(newDid)
      if KotlinText.equals(newDid, whistleDid) || KotlinText.equals(newDid, oldDid) || isServer {
        return dropRebind("did already in use")
      }
      if let orgId = conversation.orgId,
        let directoryDid = await cachedDirectoryDidOf(orgId),
        KotlinText.equals(directoryDid, newDid)
      {
        return dropRebind("did already in use")
      }
      if try await isDidAlreadyInUse(newDid, exceptConversationId: conversation.id) {
        return dropRebind("did already in use")
      }

      let superseded = OSAllocatedUnfairLock(initialState: false)
      let moveResult = await naviaRepository.rebindRatchetPeer(
        ourDid: whistleDid, oldPeerDid: oldDid, newPeerDid: newDid, bundle: bundle,
        alongside: {
          // Read again: a close or another rebind may have landed since the checks above
          guard let current = try await self.findThreadConversation(oldDid),
            current.id == conversation.id, current.status == .active,
            current.participants.contains(where: {
              !$0.isCurrentUser && KotlinText.equals($0.userId, oldDid)
            })
          else {
            superseded.withLock { $0 = true }
            throw RebindSupersededError()
          }
          _ = try await self.messageStore.reassignWireSender(
            conversationId: conversation.id, from: oldDid, to: newDid)
          try await self.messageStore.reassignTombstoneSender(
            conversationId: conversation.id, from: oldDid, to: newDid)
          try await self.rebindQuotes(conversationId: conversation.id, from: oldDid, to: newDid)
          try await self.rebindOrganizationParticipant(current, newDid)
        })
      guard case .success = moveResult else {
        // A cancel carried inside the result is not a failure of the move
        if case .error(let error) = moveResult, error.cause is CancellationError {
          throw CancellationError()
        }
        try Task.checkCancellation()
        if superseded.withLock({ $0 }) { return dropRebind("unknown thread") }
        if case .error(.validationError) = moveResult { return dropRebind("bundle refused") }
        if case .error(let error) = moveResult, let refusal = databaseRefusal(in: error) {
          throw refusal
        }
        throw RatchetSessionNotStartedError()
      }

      log.info("Whistle thread moved to a new DID")
      return .unchanged
    } catch is CancellationError {
      throw CancellationError()
    } catch is JSONError {
      return dropRebind("unreadable JSON")
    } catch {
      // Rethrown: the inbound journal keeps the frame PENDING and sends no ACK, and every step
      // above is safe to run again.
      log.error("Exception while handling a whistle rebind: \(errorTypeName(error))")
      throw error
    }
  }
}
