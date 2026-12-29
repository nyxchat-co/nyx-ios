import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// Closing a whistle, by us and by the organisation.
extension WhistleRepositoryImpl {
  /// Handles `navia-whistle/1.0/close` from the organisation (`docs/protocols/whistles.md`,
  /// "Handshake messages").
  ///
  /// Two senders can close a whistle. The thread DID, which the conversation already carries as
  /// its organisation participant, closes an accepted thread, and no nonce is involved. The opener
  /// DID closes a whistle whose thread DID the source never learned, or whose thread is already
  /// gone (`handleCloseFromOpener`). A close for an unknown or already closed thread is ignored. A
  /// thread it closes retires the link of its whistle DID.
  public func handleWhistleClose(messageJson: String) async throws -> WhistleInboundResult {
    do {
      try await sweepExpiredPendingWhistles()

      let message = try JSONObject(parsing: messageJson)
      guard let threadDid = message.optNonEmptyString(Self.fieldFrom) else {
        return .unchanged
      }
      // The note is stored under this id; one outside the whistles protocol counts as missing, as
      // in the accept.
      guard let closeId = message.optNonEmptyString(Self.fieldID),
        MessageIdRule.isValid(closeId)
      else { return .unchanged }
      let close = WhistleCloseBody.decode(message.opt(Self.fieldBody))

      // Resolved through the same rule that routes ordinary messages: a whistle that is still
      // PENDING carries the organisation's *public opener DID*, which every whistle to that
      // organisation shares. Matching on it would let one close, from the opener DID or from
      // anyone who read the public directory, shut whichever pending whistle happened to match
      // first. Only a per-thread DID, established by an accept, can close a thread.
      //
      // A CLOSED row can still list the opener DID (an earlier whistle to the same organisation
      // closed while PENDING), so it does not settle a close from that DID.
      guard let conversation = try await findThreadConversation(threadDid),
        conversation.status != .closed
      else { return try await handleCloseFromOpener(message, close, closeId) }
      // A thread DID closes its thread inside the ratchet only: a bare close names no session
      // peer, and `close` is bare for the opener DID alone
      if InboundChannel.isBare(message) {
        log.warning("Whistle close refused: a thread DID sent it without the ratchet")
        return .unchanged
      }

      // The status the thread was found in is ACTIVE: a PENDING whistle is unreachable here. The
      // close moves it from that status and no other, so one the source closed in between, or
      // another close, is not closed twice.
      let applied = try await transaction { () async throws -> Bool in
        let moved = try await conversationStore.updateStatusIfMatches(
          conversationId: conversation.id, expectedStatus: ConversationStatus.active.rawValue,
          newStatus: ConversationStatus.closed.rawValue)
        if moved == 0 { return false }
        if let note = close.note, !MessageText.isOverChatBudget(note),
          try await messageStore.findBySenderAndWireId(senderDid: threadDid, wireId: closeId) == nil
        {
          try await storeMessage(
            messageId: WireLimits.newID(), wireId: closeId, conversationId: conversation.id,
            senderDid: threadDid,
            content: note, status: .delivered,
            timestamp: InboundReceivedAt.timestampOf(message, now: clock.currentTimeMillis))
        }
        return true
      }
      if !applied {
        log.debug("Whistle close for an already closed thread, ignored")
        return .unchanged
      }
      // Nothing more arrives on the whistle DID: its link ends once it has drained
      if let whistleDid = conversation.participants.first(where: \.isCurrentUser)?.userId {
        whistleWire.retire(whistleDid)
      }

      log.info("Whistle closed by the organisation")
      return .applied(isMuted: conversation.isMuted, isHidden: conversation.isHidden)
    } catch is CancellationError {
      throw CancellationError()
    } catch is JSONError {
      // The same bytes read the same way on every run, so a retry cannot help.
      log.debug("Whistle close with unreadable JSON ignored")
      return .unchanged
    } catch {
      // Rethrown: the inbound journal keeps the frame PENDING and sends no ACK.
      log.error("Exception while handling a whistle close: \(errorTypeName(error))")
      throw error
    }
  }

  /// A close sent from the organisation's opener DID: `from` is the opener DID, `to[0]` is this
  /// whistle's DID, and the body names `org_id` and `thread_did` (and may carry `reason`/`note`).
  ///
  /// It reaches a whistle that is PENDING (the gateway closed the thread before its accept got
  /// through, or answers a repeated open for a thread it already closed) or ACTIVE (the gateway
  /// can no longer pack from the thread DID). The sender has to be the opener DID recorded for
  /// this whistle: for a PENDING one that is the organisation participant, which still carries it;
  /// for an ACTIVE one the participant has been rebound to the thread DID, so `thread_did` has to
  /// be the thread the conversation is bound to, and only then is the sender matched against the
  /// directory's DID for the whistle's organisation, so a frame that does not already name the
  /// bound thread never asks the directory. A close from anyone else is dropped.
  ///
  /// The status moves from the one validated, by compare-and-set; the directory is asked outside
  /// the transaction.
  private func handleCloseFromOpener(
    _ message: JSONObject, _ close: WhistleCloseBody, _ closeId: String
  ) async throws -> WhistleInboundResult {
    guard let openerDid = message.optNonEmptyString(Self.fieldFrom) else {
      return dropClose("no sender")
    }
    guard let whistleDid = message.optJSONArray(Self.fieldTo)?.optNonEmptyString(0) else {
      return dropClose("no recipient")
    }
    guard let orgId = close.orgId else { return dropClose("no organisation") }
    guard let threadDid = close.threadDid else { return dropClose("no thread did") }
    if !PeerDID.isWellFormed(threadDid) { return dropClose("bad thread did") }

    let found = try await findWhistleByParticipant(whistleDid)
    guard let conversation = found,
      let own = conversation.participants.first(where: \.isCurrentUser),
      KotlinText.equals(own.userId, whistleDid),
      let organisation = conversation.participants.first(where: { !$0.isCurrentUser })
    else { return dropClose("unknown whistle") }
    guard let conversationOrgId = conversation.orgId, KotlinText.equals(conversationOrgId, orgId)
    else { return dropClose("organisation mismatch") }

    let validated = conversation.status
    switch validated {
    case .pending:
      if !KotlinText.equals(organisation.userId, openerDid) { return dropClose("sender mismatch") }
    case .active:
      if !KotlinText.equals(organisation.userId, threadDid) { return dropClose("sender mismatch") }
      // The cached document, not a fresh fetch: an open thread never depends on the directory
      // being fresh, and a cancelled read answers nil like a missing one
      let directoryDid = await cachedDirectoryDidOf(orgId)
      try Task.checkCancellation()
      guard let directoryDid, KotlinText.equals(directoryDid, openerDid) else {
        return dropClose("sender mismatch")
      }
    case .closed:
      log.debug("Whistle close for an already closed whistle, ignored")
      return .unchanged
    }

    // No accept is coming for this whistle any more, and a record left behind would keep its DID
    // in the linked whistles after the link is retired below. The sender is validated above,
    // and the record goes before the status turns CLOSED: a close that dies between the two runs
    // again from the journal, finds the whistle in the status it was validated in, and finishes;
    // in the other order the replay would meet a CLOSED whistle and the record would stay.
    try await deletePendingByWhistleDid(whistleDid)
    let applied = try await transaction { () async throws -> Bool in
      let moved = try await conversationStore.updateStatusIfMatches(
        conversationId: conversation.id, expectedStatus: validated.rawValue,
        newStatus: ConversationStatus.closed.rawValue)
      if moved == 0 { return false }
      if let note = close.note, !MessageText.isOverChatBudget(note),
        try await messageStore.findBySenderAndWireId(
          senderDid: organisation.userId, wireId: closeId) == nil
      {
        try await storeMessage(
          messageId: WireLimits.newID(), wireId: closeId, conversationId: conversation.id,
          senderDid: organisation.userId,
          content: note, status: .delivered,
          timestamp: InboundReceivedAt.timestampOf(message, now: clock.currentTimeMillis))
      }
      return true
    }
    if !applied {
      log.debug("Whistle close for an already closed whistle, ignored")
      return .unchanged
    }
    whistleWire.retire(whistleDid)

    log.info("Whistle closed by the organisation's opener DID")
    return .applied(isMuted: conversation.isMuted, isHidden: conversation.isHidden)
  }

  /// The DID the cached directory lists for `orgId`, or nil when none is cached or it lists no
  /// such organisation. Makes no request.
  func cachedDirectoryDidOf(_ orgId: String) async -> String? {
    for await directory in orgDirectoryRepository.observeDirectory() {
      return directory?.orgs.first { KotlinText.equals($0.id, orgId) }?.did
    }
    return nil
  }

  /// Closes a whistle from the source side.
  ///
  /// A whistle that is still PENDING closes here and sends nothing: the only recipient on file is
  /// the opener DID, which receives the open and nothing else. The pending record and the whistle
  /// DID's route stay until the accept: it names the thread, and the close goes there
  /// (`handleWhistleAccept`); until then they expire with the record. The move is a
  /// compare-and-set from PENDING, so an accept that landed first is not undone: the status is
  /// read again, and the whistle, ACTIVE now, closes the way an accepted one does.
  ///
  /// An ACTIVE one wakes the whistle's link and waits up to
  /// `AppConstants.Whistle.closeWaitForLink` for it to authenticate before sending. A send failure,
  /// or a link that is still down when the wait runs out, returns the error and leaves the
  /// conversation ACTIVE. Marking it closed locally anyway would tell the user the organisation
  /// had been informed when it has not, and would disable the only control that could retry. A
  /// whistle it closes retires the link of its whistle DID.
  public func closeWhistle(conversationId: String, reason: WhistleCloseReason) async
    -> AppResult<Void>
  {
    do {
      // A second pass only when the compare-and-set from PENDING lost to an accept
      for _ in 0..<2 {
        let entity = try await conversationStore.getConversationById(conversationId)
        guard let conversation = entity.map({ ConversationMapper.toDomainModel($0) }) else {
          return .error(.validationError(message: "Conversation does not exist"))
        }
        if conversation.type != .whistle {
          return .error(.validationError(message: "Conversation is not a whistle"))
        }
        switch conversation.status {
        case .closed:
          // Already closed: nothing to send, nothing to change.
          return .success(())
        case .pending:
          let moved = try await conversationStore.updateStatusIfMatches(
            conversationId: conversationId, expectedStatus: ConversationStatus.pending.rawValue,
            newStatus: ConversationStatus.closed.rawValue)
          if moved > 0 { return .success(()) }
        case .active:
          return try await sendClose(conversation, reason)
        }
      }
      return .error(.messageError(message: "Could not close the whistle"))
    } catch is CancellationError {
      return .error(
        .messageError(message: "Could not close the whistle", cause: CancellationError()))
    } catch {
      log.error("Could not close the whistle: \(errorTypeName(error))")
      return .error(.messageError(message: "Could not close the whistle"))
    }
  }

  private func sendClose(_ conversation: Conversation, _ reason: WhistleCloseReason) async throws
    -> AppResult<Void>
  {
    guard let whistleDid = conversation.participants.first(where: \.isCurrentUser)?.userId,
      let peerDid = conversation.participants.first(where: { !$0.isCurrentUser })?.userId
    else { return .error(.validationError(message: "Whistle has no participants")) }

    let sent = try await sendCloseTo(whistleDid, peerDid, reason)
    if case .success = sent {
      try await conversationStore.updateStatus(
        conversationId: conversation.id, status: ConversationStatus.closed.rawValue)
      // Nothing more arrives on the whistle DID: its link ends once it has drained
      whistleWire.retire(whistleDid)
      try await deletePendingByWhistleDid(whistleDid)
    }
    return sent
  }

  /// Packs and sends a source-side `close` from `whistleDid` to `peerDid`, a thread DID, on the
  /// whistle's own link.
  ///
  /// The link is woken and waited for, up to `AppConstants.Whistle.closeWaitForLink`, before
  /// anything is packed: a close tapped while Tor starts would otherwise fail at once and leave the
  /// user to retry by hand. When the wait runs out nothing is sent and the caller leaves the
  /// whistle as it was.
  func sendCloseTo(_ whistleDid: String, _ peerDid: String, _ reason: WhistleCloseReason)
    async throws -> AppResult<Void>
  {
    let up = await whistleWire.awaitUp(whistleDid, timeout: AppConstants.Whistle.closeWaitForLink)
    try Task.checkCancellation()
    if !up {
      log.warning("Whistle close not sent: the link did not authenticate in time")
      return .error(.networkError(message: "Could not send the whistle close"))
    }

    // `thread_id` is omitted: the source never stores one, and the organisation resolves the
    // thread from the sender DID (`docs/protocols/whistles.md`, "Handshake messages"). `note` is
    // omitted too: the source side has no note to send. A note added here goes through
    // `WireLimits.withoutNul` like the basic-message bodies.
    var envelope = JSONObject()
    envelope.put(Self.fieldID, WireLimits.newID())
    envelope.put(Self.fieldType, DIDCommType.whistleClose.rawValue)
    envelope.put(Self.fieldFrom, whistleDid)
    envelope.put(Self.fieldTo, JSONArray([peerDid]))
    envelope.put(Self.fieldBody, WhistleCloseBody.encoded(reason: reason))

    do {
      let answer = try await whistleWire.send(
        whistleDid: whistleDid, to: peerDid, envelope: try Self.text(of: envelope),
        openNavia: true)
      switch answer {
      case .acked:
        return .success(())
      case .nacked, .unpaidAgain, .notConnected, .timedOut, .failed:
        log.warning("The whistle close was not accepted")
        return .error(.networkError(message: "Could not send the whistle close"))
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.error("Could not send the whistle close: \(errorTypeName(error))")
      return .error(.cryptoError(message: "Could not pack the whistle close"))
    }
  }
}
