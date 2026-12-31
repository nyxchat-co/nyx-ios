import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxOnion
import NyxProtocol
import os

/// The dispatch stage: the handlers, one message at a time, and the replay of the journal.
extension WebSocketManager {
  /// The dispatch stage: journals one message, hands it to every handler, waits for all of them,
  /// then ACKs the delivery once they have succeeded.
  ///
  /// The handler set is snapshotted first, and a message of a connection `disconnect()` ended is
  /// then dropped with no row, no handler and no ACK. The session close removes the handlers only
  /// after `disconnect()`, so a snapshot that misses a removed handler was taken after the retire,
  /// and the check that follows sees it. Each message runs under `dispatchLock`, so once
  /// `disconnect()` has retired a connection, one pass through that lock (`awaitInboundIdle()`)
  /// outlasts every handler that will ever run a message of it. `replayInbox()` takes the same lock.
  ///
  /// A message whose id falls outside `docs/protocols/whistles.md`, "Transport: one socket over Tor
  /// per whistle" (`MessageId.isValid(_:)`) is dropped ahead of the journal, its first database
  /// write, with an ACK when it has a target. A transport frame writes no row and reaches no
  /// handler.
  ///
  /// ## The inbound journal
  /// Every other message goes through `InboxJournaling`, keyed by the frame's digest
  /// (`FrameDigest`) and, as a second unique key, by (sender, message id):
  ///  1. `admit(_:)` finds the frame's row or writes it `PENDING`, with the unpacked document, in
  ///     one transaction, and counts the run about to start as an attempt. Nothing has run yet, so
  ///     a process that dies before the commit leaves no trace and the redelivered frame is
  ///     admitted afresh; one that dies during the handlers has spent the attempt, so a frame that
  ///     kills the process cannot run first at every session start for good;
  ///  2. a row that is `DONE` or `DEAD` is a duplicate: its delivery is ACKed and nothing else
  ///     happens, whatever became of the original's ACK. A `PENDING` row is a frame whose handlers
  ///     did not finish, and they run again from the row;
  ///  3. the handlers run from the row. When every one returns, the row goes `DONE` and loses its
  ///     payload, and only then is the delivery ACKed. A handler that throws leaves the row
  ///     `PENDING` and sends no ACK, so the mediator redelivers; the
  ///     `AppConstants.WebSocket.inboxMaxHandlerAttempts`th failure marks the row `DEAD`, logs it
  ///     and ACKs, so one frame cannot hold a delivery slot for good. Handlers that met a closed
  ///     key gate, a connection `disconnect()` ended or a full disk are interrupted rather than
  ///     failed: the row stays `PENDING` and gives its attempt back. The mediator hands such a frame
  ///     over again a minute later at the earliest, which is what paces the runs.
  ///
  /// A `PENDING` row is also replayed at every session start (`replayInbox()`), before the first
  /// frame of the new socket. Every handler is idempotent, because a frame whose first run died
  /// part way runs them all again. A delivery needs a handler set: a message that finds none is
  /// left unjournaled and unACKed for the mediator to redeliver. When the journal itself fails,
  /// the step ends with the delivery unACKed, for redelivery.
  func dispatch(_ message: DecodedMessage) async throws {
    // What a frame calls for may go only on the mailbox it came on (`MailboxReach`)
    let mailbox = message.origin.flatMap { $0.isMailbox ? $0.whistleDid : nil }
    try await MailboxReach.$current.withValue(MailboxReach(mailbox: mailbox)) {
      try await dispatchLock.withLock { try await dispatchLocked(message) }
    }
  }

  private func dispatchLocked(_ message: DecodedMessage) async throws {
    // First, before the retire check: see dispatch(_:) for why this snapshot is then complete.
    let handlers = handlers.withLock { $0 }
    if isRetired(message.generation, origin: message.origin) {
      log.debug("Message of a connection closed by disconnect - left for redelivery")
      return
    }

    // the protocol: the id is the receiver's storage and dedupe key, so one outside the limits is
    // settled here, before the journal and before any row is keyed on it. The line carries no id.
    if let messageID = message.messageID, !MessageId.isValid(messageID) {
      log.warning(
        "Inbound message id outside the protocol limits - dropped; ACKed when it has a delivery target"
      )
      Diag.event(.recvDrop, (.reason, Diag.dropBadID))
      if let ackTarget = message.ackTarget {
        launchAck(ackTarget, generation: message.generation, origin: message.origin)
      }
      return
    }

    if message.transportOnly {
      if let ackTarget = message.ackTarget {
        launchAck(ackTarget, generation: message.generation, origin: message.origin)
      }
      return
    }

    // A peer frame that is neither in the ratchet nor one of the types that go bare is refused:
    // downgrade protection (navia's `docs/protocol.md`). It is ACKed, so it holds no
    // delivery slot, and counted, so the drops are not silent.
    if ratchet != nil, message.ratchetFrame == nil,
      !RatchetWire.bareTypes.contains(message.type ?? "")
    {
      let refused = bareRefused.withLock { count in
        count += 1
        return count
      }
      Diag.event(.recvDrop, (.reason, Diag.dropBareFrame))
      log.warning(
        "Bare peer frame outside the allow-list refused (\(refused) so far) - ACKed when it has a delivery target"
      )
      if let ackTarget = message.ackTarget {
        launchAck(ackTarget, generation: message.generation, origin: message.origin)
      }
      return
    }

    // Every message that is not transport only was unpacked with a proven sender and has an id.
    guard let messageID = message.messageID, let senderDID = message.senderDID,
      let frameDigest = message.frameDigest
    else {
      log.error("Decoded message without an id or a sender - dropped")
      return
    }
    // A row with nothing to run it would turn the redelivery into a duplicate no handler sees.
    if handlers.isEmpty {
      log.warning("No message handler registered - message left for redelivery")
      return
    }
    if setAside.withLock({ $0.contains(frameDigest) }) {
      log.debug("Inbound message set aside after damage - left for the next start")
      return
    }
    let candidate = InboxRow(
      frameDigest: frameDigest, senderDid: senderDID, messageId: messageID,
      payload: message.handlerJSON, state: .pending, attempts: 0,
      receivedAt: wallClock.currentTimeMillis)

    // The attempt a full disk did not take back goes first: while it still cannot be written, the
    // delivery stays with the mediator and spends no other
    try await giveBackAttempt(frameDigest)

    // The run is counted here, as the row is taken in, so a run that never settles still spends
    // its attempt; a row whose attempts are all spent comes back DEAD.
    guard let row = try await admit(message, candidate: candidate) else { return }
    if row.state != .pending {
      inboundLog.warning("MESSAGE ALREADY PROCESSED - Skipping duplicate")
      // Still ACK it: the mediator holds this delivery until it is ACKed, whatever became of the
      // original's ACK.
      if let ackTarget = message.ackTarget {
        launchAck(
          ackTarget, generation: message.generation, origin: message.origin,
          receivedAt: message.receivedAt)
      }
      return
    }

    inboundLog.info("NOTIFYING \(handlers.count) MESSAGE HANDLERS")
    let outcome = try await runHandlers(
      handlers, handlerJSON: row.payload ?? candidate.payload ?? "",
      generation: message.generation, origin: message.origin)
    if try await settle(row, outcome) {
      // The delivery leaves only once the row is DONE, or DEAD after its last attempt; this also
      // paces the mediator to the speed of the handlers.
      if let ackTarget = message.ackTarget {
        launchAck(
          ackTarget, generation: message.generation, origin: message.origin,
          receivedAt: message.receivedAt)
      }
    }
  }

  /// Takes `message` into the journal and returns its row, or nil when the frame is settled without
  /// a handler (its delivery is ACKed here).
  ///
  /// A ratchet frame is opened by `RatchetReceiving.receive` in the same transaction that writes
  /// the row: the frame is decrypted, the session blob stored and the row admitted under the inner
  /// message's id, with the inner message's handler document as its payload, so a kill leaves
  /// either nothing (the redelivered frame decrypts again) or a PENDING row the replay finishes. A
  /// frame already in the journal is never decrypted a second time. A frame no session opens, or
  /// that is a duplicate, stale or refused, is dropped with an ACK (`RatchetDropReason`); a reset
  /// is asked for where the failure says the peer's session is lost. Any other failure throws and
  /// leaves the frame for the mediator to redeliver.
  private func admit(_ message: DecodedMessage, candidate: InboxRow) async throws -> InboxRow? {
    guard let frame = message.ratchetFrame else {
      return try await inboxJournal().admit(candidate).row
    }
    guard let ratchet else {
      log.error("A ratchet frame needs the ratchet layer - dropped")
      return nil
    }
    guard try await ratchet.admits(frame) else {
      log.warning("Ratchet frame from a DID no device list names - dropped")
      if let ackTarget = message.ackTarget {
        launchAck(ackTarget, generation: message.generation, origin: message.origin)
      }
      return nil
    }
    // Above the wire a peer is its root: the handlers see the root as sender, our root as
    // recipient, and the device DID the frame came from as `via`
    let from = try await ratchet.rootOf(frame.peerDid)
    var roots: [String] = []
    for did in frame.to { roots.append(try await ratchet.rootOf(did)) }
    let to = roots
    let via = from == frame.peerDid ? nil : frame.peerDid
    let receivedAt = message.receivedAt
    let outcome = try await ratchet.receive(frame, candidate: candidate) { inner in
      InboundMessageJson.render(
        InboundMessageJson.build(
          id: inner.id, type: inner.type, from: from, to: to, body: inner.body,
          receivedAt: receivedAt, channel: InboundChannel.ratchet,
          createdTime: frame.createdTimeSeconds, sentAt: inner.sentAt, via: via, dl: inner.dl,
          innerCreated: inner.createdTime))
    }
    switch outcome {
    case .admitted(let admission):
      return admission.row
    case .dropped(let reason):
      let dropped = ratchetDropped.withLock { count in
        count += 1
        return count
      }
      Diag.event(.recvDrop, (.reason, RatchetDropReason.allCases.firstIndex(of: reason) ?? 0))
      log.warning(
        "Ratchet frame settled without a handler: \(reason.rawValue) (\(dropped) so far)")
      if let ackTarget = message.ackTarget {
        launchAck(ackTarget, generation: message.generation, origin: message.origin)
      }
      return nil
    }
  }

  /// How one run of the handlers over a message ended.
  private enum HandlerOutcome {
    /// Every handler returned.
    case completed
    /// A handler threw, with the session still open.
    case failed
    /// The session closed under the handlers (the key gate refused a Navia open, or `disconnect()`
    /// ended the connection), or the phone's storage is full, so the run says nothing about the
    /// message.
    case interrupted
    /// A handler's query met a damaged page of the database, which says nothing about the
    /// message either, but which a run again in this process would meet again.
    case damaged
  }

  /// Runs every handler of `handlers` over `handlerJSON`, each isolated, so one that throws still
  /// lets the others see the message. `generation` is the connection the message arrived on, or
  /// nil for a replay, which belongs to none.
  ///
  /// A Navia open the key gate refuses while the handlers run means the session closed under them
  /// and outlasted its wait for them: see "Navia lifecycle" in the class comment. The count is the
  /// process's, so a refusal elsewhere in the meantime warns here too.
  ///
  /// - Throws: `CancellationError` when the stage itself is cancelled.
  private func runHandlers(
    _ handlers: [Handler], handlerJSON: String, generation: Int?,
    origin: (any InboundOrigin)? = nil
  ) async throws -> HandlerOutcome {
    do {
      if try await dropsForBlock(handlerJSON) { return .completed }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // Whether the contact is blocked is unknown: no handler sees the message, and it is not
      // acknowledged
      log.error("Inbound block check failed: \(errorTypeName(error))")
      guard let refusal = databaseRefusal(in: error) else { return .failed }
      return refusal.isDamage ? .damaged : .interrupted
    }
    let refusalsBefore = keyGate.refusalCount(.naviaOpen)
    var failed = false
    var refused: DatabaseRefused?
    for handler in handlers {
      do {
        if try await !runHandler(handler, handlerJSON) { failed = true }
      } catch let refusal as DatabaseRefused {
        refused = refusal
        break
      }
    }
    let gateRefused = keyGate.refusalCount(.naviaOpen) != refusalsBefore
    if gateRefused {
      log.warning("Inbound message handlers met the closed key gate - message left incomplete")
    }
    if let refused {
      log.warning("Inbound message handlers met a refused database - message left incomplete")
      if refused.isDamage { return .damaged }
    }
    if gateRefused || refused != nil || generation.map({ isRetired($0, origin: origin) }) == true {
      return .interrupted
    }
    return failed ? .failed : .completed
  }

  /// The types of a blocked contact that still reach a handler once opened: the session's own
  /// upkeep (the bare types, a ratchet hello) and `chat-delete`, which the
  /// chat's handler turns into a close of a blocked chat. Everything else is dropped.
  private static let keptWhenBlocked = RatchetWire.bareTypes.union([
    RatchetWire.typeHello, DIDCommType.chatDelete.rawValue,
  ])

  /// Whether `handlerJSON` is a message of a blocked contact that no handler may see. The frame
  /// was opened, so the ratchet has moved on, and it is settled and ACKed like any other. Throws
  /// when the answer cannot be read.
  private func dropsForBlock(_ handlerJSON: String) async throws -> Bool {
    guard let isBlockedPeer, let json = try? JSONObject(parsing: handlerJSON),
      !Self.keptWhenBlocked.contains(json.optString("type"))
    else { return false }
    let from = json.optString("from")
    if from.isEmpty { return false }
    return try await isBlockedPeer(from)
  }

  /// Runs one `handler`, returning false when it threw. A cancellation is rethrown only when the
  /// stage's own task is being cancelled; a stray one, such as a timeout's leaking out of the
  /// handler, is a failure of the handler, not of the stage. The log names the error's type only.
  private func runHandler(_ handler: Handler, _ handlerJSON: String) async throws -> Bool {
    do {
      try await handler.body(handlerJSON)
      return true
    } catch is CancellationError {
      try Task.checkCancellation()
      log.error("Inbound handler raised a stray CancellationError - continuing")
      return false
    } catch {
      // A database that refuses its access says nothing about the message: it keeps its attempt.
      // An `AppError` carries the failure it was made from, and a handler wraps what its store threw.
      if let refusal = databaseRefusal(in: error) {
        throw DatabaseRefused(isDamage: refusal.isDamage)
      }
      log.error("Inbound handler failed: \(errorTypeName(error))")
      return false
    }
  }

  /// A handler met a database that refuses its access: the lock's close, damage, or a full disk.
  private struct DatabaseRefused: Error {
    let isDamage: Bool
  }

  /// Settles the `PENDING` journal `row` after a run of the handlers ended as `outcome`.
  ///
  /// - Returns: True when the delivery may be ACKed: the row is `DONE`, or the attempt was the last
  ///   one and the row is `DEAD`.
  private func settle(_ row: InboxRow, _ outcome: HandlerOutcome) async throws -> Bool {
    do {
      return try await record(row, outcome)
    } catch let refusal as any DatabaseRefusal where refusal.refusesSession {
      // The journal is refused too: the attempt is owed back, and the delivery stays unACKed
      unreleasedAttempts.withLock { _ = $0.insert(row.frameDigest) }
      return false
    }
  }

  /// Gives back the attempt of the row `digest` that a refusing journal did not take, if it owes
  /// one.
  private func giveBackAttempt(_ digest: String) async throws {
    guard unreleasedAttempts.withLock({ $0.contains(digest) }) else { return }
    _ = try await inboxJournal().releaseAttempt(digest)
    unreleasedAttempts.withLock { _ = $0.remove(digest) }
  }

  private func record(_ row: InboxRow, _ outcome: HandlerOutcome) async throws -> Bool {
    let journal = inboxJournal()
    switch outcome {
    case .completed:
      _ = try await journal.markDone(row.frameDigest)
      return true
    case .failed:
      let failed = try await journal.recordFailure(row.frameDigest)
      if failed?.state == .dead {
        // Counts only: an id or a DID would reach the log.
        log.error(
          "Inbound message given up on after \(failed?.attempts ?? row.attempts) attempt(s) - ACKed"
        )
        return true
      }
      log.warning(
        "Inbound handlers failed (attempt \(failed?.attempts ?? row.attempts)) - message left for redelivery"
      )
      return false
    case .interrupted:
      // The run said nothing about the frame, so it gives its attempt back: a session that closes
      // under the handlers must not walk a healthy message to DEAD.
      _ = try await journal.releaseAttempt(row.frameDigest)
      log.debug("Inbound handlers interrupted - message left PENDING")
      return false
    case .damaged:
      // Unacknowledged and unspent: the frame is set aside for the rest of the process, so the
      // others go on and a redelivery or a replay does not meet the page again, and it runs once
      // more after the next start
      setAside.withLock { _ = $0.insert(row.frameDigest) }
      _ = try await journal.releaseAttempt(row.frameDigest)
      log.warning("Inbound handlers met a damaged page - message set aside until the next start")
      return false
    }
  }

  /// Runs the handlers over every `PENDING` journal row, oldest first: the frames a previous
  /// session took in and did not finish, because the process died or the session closed under
  /// their handlers. `WebSocketInitializer` calls it once the handlers are registered and before it
  /// connects, so these frames are handled before the first frame of the new socket.
  ///
  /// A replay settles a row as a delivery's run does (`settle(_:_:)`): the row whose handlers
  /// complete goes `DONE` and loses its payload, so the mediator's redelivery of the frame, which
  /// never got its ACK, is ACKed as a duplicate with no second run, and a frame that never comes
  /// back leaves nothing behind. Each run counts an attempt when it is claimed, before the
  /// handlers act, so a row whose handlers never return goes `DEAD` once its attempts are spent,
  /// without running again; a run whose handlers fail or are interrupted is settled as a
  /// delivery's is. Nothing is ACKed here: a replay has no connection. Returns at once when no
  /// handler is registered, leaving the rows for the next session.
  public func replayInbox() async {
    try? await dispatchLock.withLock {
      await runIsolated("replay") {
        let handlers = self.handlers.withLock { $0 }
        if handlers.isEmpty {
          self.log.debug("No message handler registered - journal replay skipped")
          return
        }
        for digest in self.unreleasedAttempts.withLock({ Array($0) }) {
          try await self.giveBackAttempt(digest)
        }
        let aside = self.setAside.withLock { $0 }
        let pending = try await self.inboxJournal().pending().filter {
          !aside.contains($0.frameDigest)
        }
        if !pending.isEmpty {
          self.log.info("Replaying \(pending.count) pending inbound message(s)")
        }
        for pendingRow in pending {
          try Task.checkCancellation()
          await self.runIsolated("replay row") {
            // Counted before the handlers run, like a delivery: a row whose handlers killed or
            // hung the process last time has spent that attempt, and goes DEAD here once all of
            // them are spent, instead of running first at every session start.
            guard let row = try await self.inboxJournal().claim(pendingRow.frameDigest) else {
              return
            }
            if row.state != .pending {
              self.log.error(
                "Inbound message given up on after \(row.attempts) attempt(s) - replay skipped")
              return
            }
            guard let payload = row.payload else { return }
            // A replay came on no link: what it calls for waits for its mailbox's next one
            let outcome = try await MailboxReach.$current.withValue(MailboxReach(mailbox: nil)) {
              try await self.runHandlers(handlers, handlerJSON: payload, generation: nil)
            }
            _ = try await self.settle(row, outcome)
          }
        }
      }
    }
  }
}
