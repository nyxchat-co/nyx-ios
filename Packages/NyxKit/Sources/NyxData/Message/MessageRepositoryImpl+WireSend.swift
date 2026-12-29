import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// Packing and writing the copies of a message, and holding it while the wire is not ready.
extension MessageRepositoryImpl {
  /// What one group fan-out did: the copies the mediator queued, and whether it held the rest for
  /// an update.
  struct FanOut {
    let delivered: Int
    let held: Bool
    /// A copy was refused for want of a mark that the wallet had no token to pay for.
    var needsSubscription = false
  }

  /// The group fan-out: the members in chunks of `AppConstants.Mediator.groupCopyChunkSize`, each
  /// chunk's copies packed and written together. A copy that fails to pack is left out of its
  /// chunk. Each copy's recipient row goes `SENDING → SENT` when the
  /// mediator ACKs that copy, and stays `SENDING` for the caller to fail when it does not.
  ///
  /// A chunk the mediator refuses with `update_required` ends the fan-out, since every later copy
  /// would be refused the same way.
  func sendCopies(
    _ message: Message, envelopes: GroupEnvelopes, backUp: Bool, ourGroupDid: String,
    recipientDids: [String]
  ) async throws -> FanOut {
    var delivered = 0
    var needsSubscription = false
    var backedUp = !backUp
    let navia = navia
    let log = log

    let packCopy: @Sendable (String) async throws -> RoutedFrame? = { recipientDid in
      do {
        return try await navia.packRouted(
          envelopes.envelope(for: recipientDid), from: ourGroupDid, to: recipientDid)
      } catch is CancellationError {
        throw CancellationError()
      } catch is RatchetNoSessionError {
        // The copy waits for a session with this member: its row is not failed and spends no retry
        _ = try await self.messageStore.transitionRecipientStatus(
          messageId: message.id, recipientDid: recipientDid, from: Self.recipientSettleFrom,
          to: MessageRecipientStatus.awaitingSession.rawValue, now: self.clock.currentTimeMillis)
        return nil
      } catch {
        log.error("Failed to pack group message for a recipient: \(errorTypeName(error))")
        return nil
      }
    }

    for start in stride(
      from: 0, to: recipientDids.count, by: AppConstants.Mediator.groupCopyChunkSize)
    {
      let chunk = Array(
        recipientDids[
          start..<min(start + AppConstants.Mediator.groupCopyChunkSize, recipientDids.count)]
      )
      // Each copy with the recipient it is for, so the copies the mediator took name their rows
      let packChunk: @Sendable () async throws -> [Copy<String>] = {
        var copies: [Copy<String>] = []
        for recipientDid in chunk {
          if let frame = try await packCopy(recipientDid) {
            copies.append(Copy(key: recipientDid, frame: frame))
          }
        }
        return copies
      }
      let copies = try await packChunk()
      if copies.isEmpty { continue }
      if try await isGone(message) { break }

      // One backup copy is enough: the plaintext is identical across recipients, and the Navia
      // store is keyed by message id.
      if !backedUp {
        backedUp = true
        try await backUpPackedMessage(message.id, copies[0].frame.frame)
      }

      let wire = try await sendConfirmed(
        copies: copies, failureLog: "Failed to send a group message copy",
        repack: { recipientDid in try await packCopy(recipientDid) },
        onGone: { recipientDid in
          try await self.recipientGone(message.id, recipientDid: recipientDid)
        },
        onAcked: { recipientDid in
          self.followers()?.frameWent(to: recipientDid)
          try await self.recipientSent(message.id, recipientDid: recipientDid)
        })
      delivered += wire.acked.count
      needsSubscription = needsSubscription || wire.needsSubscription
      if wire.acked.count < copies.count && !wire.held {
        log.error(
          "The mediator took \(wire.acked.count) of \(copies.count) copies of a group message")
      }
      if wire.held {
        return FanOut(delivered: delivered, held: true, needsSubscription: needsSubscription)
      }
    }
    return FanOut(delivered: delivered, held: false, needsSubscription: needsSubscription)
  }

  /// `sendCopies` for a group DID that is a mailbox: each copy is packed and written by that
  /// mailbox's own link, one after the other, and never on the main socket. A copy the link does
  /// not take stays unsent for the caller to fail, and the outbox sends it again; a member with no
  /// session yet waits for one. Nothing is backed up, as the frame is private to its link.
  func sendCopiesOnLink(
    _ message: Message, envelopes: GroupEnvelopes, ourGroupDid: String, recipientDids: [String]
  ) async throws -> FanOut {
    var delivered = 0
    for recipientDid in recipientDids {
      try Task.checkCancellation()
      let answer: AckResult
      do {
        answer = try await whistleWire.send(
          whistleDid: ourGroupDid, to: recipientDid,
          envelope: envelopes.envelope(for: recipientDid), openNavia: true)
      } catch is CancellationError {
        throw CancellationError()
      } catch is RatchetNoSessionError {
        _ = try await messageStore.transitionRecipientStatus(
          messageId: message.id, recipientDid: recipientDid, from: Self.recipientSettleFrom,
          to: MessageRecipientStatus.awaitingSession.rawValue, now: clock.currentTimeMillis)
        continue
      } catch {
        log.error("Failed to send a group message copy on its link: \(errorTypeName(error))")
        continue
      }
      switch answer {
      case .acked:
        followers()?.frameWent(to: recipientDid)
        try await recipientSent(message.id, recipientDid: recipientDid)
        delivered += 1
      case .nacked(.updateRequired, _):
        return FanOut(delivered: delivered, held: true)
      case .nacked(.gone, _):
        try await recipientGone(message.id, recipientDid: recipientDid)
      case .nacked, .unpaidAgain, .timedOut, .notConnected, .failed:
        continue
      }
    }
    return FanOut(delivered: delivered, held: false)
  }

  /// One packed copy of a send, with the key it is told apart by: the recipient's DID.
  struct Copy<Key: Sendable>: Sendable {
    let key: Key
    let frame: RoutedFrame
  }

  /// What `sendConfirmed` came to: the keys the mediator ACKed, whether it held the rest for an
  /// update, and whether a copy it did not ACK failed for a reason that will pass (no answer, no
  /// socket, a rate limit) rather than because the mediator refused it. `needsSubscription` says a
  /// copy was refused for want of a mark that the wallet had no token to pay for, `gone` that a
  /// recipient's account is closed.
  struct Wire<Key> {
    let acked: [Key]
    let held: Bool
    var unconfirmed = false
    var needsSubscription = false
    var gone = false
  }

  /// Writes `copies` and reads the mediator's answer to each one's forward id.
  ///
  /// A copy counts as sent when the mediator ACKed it; `onAcked` runs for it at once. A NACK of
  /// `update_required` ends the send as held: the copies not yet ACKed are not tried again. A NACK
  /// of `rate_limited` holds the send for its `retry_after_s` when that is at most
  /// `AppConstants.Mediator.rateLimitHoldMax`, and sends the copies it refused again, packed anew
  /// under a new forward id, at most `AppConstants.Mediator.rateLimitMaxHolds` times;
  /// the wait holds the conversation's send queue, which keeps its messages in order, and no other
  /// send. A longer `retry_after_s` (the mediator's answer to a full queue or a spent daily quota
  /// is an hour) is not waited out: the copy stays unsent at once for the caller to fail, and the
  /// outbox sends it again. So does every `rate_limited` copy of a send under `noRateLimitHold`,
  /// the replays and the whistle flush, which hold a lock or the inbound stage and so never sleep.
  /// A NACK of `gone` (the recipient's account is closed) is final for that copy only: `onGone`
  /// runs for it, it is never sent again, and the other copies go on. Any other answer, or none,
  /// leaves the copy unsent for the caller to fail.
  ///
  /// A write the socket refuses, or an error, ends the copy with what was ACKed so far.
  func sendConfirmed<Key: Sendable>(
    copies: [Copy<Key>], failureLog: String,
    repack: (Key) async throws -> RoutedFrame?,
    onGone: (Key) async throws -> Void = { _ in },
    onAcked: (Key) async throws -> Void = { _ in }
  ) async throws -> Wire<Key> {
    var acked: [Key] = []
    var pending = copies
    var holds = 0
    var unconfirmed = false
    var needsSubscription = false
    var fundedOnce = false
    var gone = false
    let holdAllowed = !Self.noRateLimitHold
    while !pending.isEmpty {
      let answers = try await answersTo(frames: pending.map(\.frame), failureLog: failureLog)

      var limited: [Key] = []
      var unpaid: [Copy<Key>] = []
      var funded: [Key] = []
      var waitSeconds: Int64 = 0
      for (index, copy) in pending.enumerated() {
        switch answers[index] {
        case .acked:
          acked.append(copy.key)
          try await onAcked(copy.key)
        case .nacked(.updateRequired, _):
          log.warning(
            "The mediator refuses this build - the send stays queued until the app is updated")
          return Wire(
            acked: acked, held: true, unconfirmed: unconfirmed,
            needsSubscription: needsSubscription)
        case .nacked(.paymentRequired, _):
          unpaid.append(copy)
        case .nacked(.rateLimited, let retryAfterSeconds):
          unconfirmed = true
          let seconds = max(
            retryAfterSeconds ?? AppConstants.Mediator.rateLimitHoldDefault.wholeSeconds, 1)
          if holdAllowed && seconds <= AppConstants.Mediator.rateLimitHoldMax.wholeSeconds {
            limited.append(copy.key)
            waitSeconds = max(waitSeconds, seconds)
          } else {
            log.warning(
              "The mediator rate-limited a message copy for \(seconds)s - not held, the outbox sends it again"
            )
          }
        case .nacked(.gone, _):
          log.warning("The mediator answered gone to a message copy - not sent again")
          gone = true
          try await onGone(copy.key)
        case .nacked(let code, _):
          log.warning("The mediator refused a message copy (\(code.rawValue))")
        default:
          unconfirmed = true
          log.warning("A message copy was not confirmed by the mediator")
        }
      }
      if !unpaid.isEmpty {
        if fundedOnce {
          unconfirmed = true
        } else {
          switch await fundMarks(of: unpaid.map(\.frame)) {
          case .funded:
            fundedOnce = true
            funded = unpaid.map(\.key)
          case .noToken:
            // A group frame stays owed and is parked for the next inbound group frame
            // (`IncomingGroupMessageHandler`); a user message reads the flag and is parked
            needsSubscription = true
            unconfirmed = true
          case .unavailable: unconfirmed = true
          }
        }
      }
      holds += 1
      if (limited.isEmpty && funded.isEmpty) || holds > AppConstants.Mediator.rateLimitMaxHolds {
        break
      }

      if !limited.isEmpty {
        log.debug(
          "The mediator rate-limited \(limited.count) message copy(ies) - holding the send for \(waitSeconds)s"
        )
        try await sleeper.sleep(for: .seconds(waitSeconds))
      }
      var repacked: [Copy<Key>] = []
      for key in limited + funded {
        if let frame = try await repack(key) { repacked.append(Copy(key: key, frame: frame)) }
      }
      pending = repacked
    }
    return Wire(
      acked: acked, held: false, unconfirmed: unconfirmed, needsSubscription: needsSubscription,
      gone: gone)
  }

  /// Answers the `payment_required` NACKs of `frames` in one request: the marks of all of them go
  /// in one `fund` frame, on the main socket they came on: a copy may be for a device of the peer,
  /// whose DID no lookup knows. A frame with no marks to pay for (a whistle's) or a build with no
  /// wallet cannot pay.
  private func fundMarks(of frames: [RoutedFrame]) async -> PayFundResult {
    let required = frames.flatMap(\.payRequired)
    guard let payFunding, !required.isEmpty else { return .unavailable }
    return await payFunding.fund(
      required: required, optional: frames.flatMap(\.payOptional), on: .main)
  }

  /// The mediator's answer to each of `frames`, each written alone, one after the other, as a plain
  /// send. A write the socket refuses, a frame over the budget or an answer that does not come is
  /// `.notConnected` for that frame, never a throw: one copy's failure must not end the others,
  /// except an `update_required` NACK, which answers every frame behind it unwritten. A failure is
  /// logged as `failureLog` and the error's type only.
  private func answersTo(frames: [RoutedFrame], failureLog: String) async throws
    -> [AckResult]
  {
    var answers: [AckResult] = []
    for frame in frames {
      // The mediator refuses every forward of this build, so the frames behind it are not written
      if let last = answers.last, case .nacked(.updateRequired, _) = last {
        answers.append(last)
        continue
      }
      do {
        try await webSocketRepository.sendRouted(frame)
        answers.append(.acked)
      } catch is CancellationError {
        throw CancellationError()
      } catch let nacked as MediatorNackedError {
        answers.append(.nacked(code: nacked.code, retryAfterSeconds: nacked.retryAfterSeconds))
      } catch {
        log.error("\(failureLog): \(errorTypeName(error))")
        answers.append(.notConnected)
      }
    }
    return answers
  }

  /// Whether a send waits for an update of the app: the mediator refuses forwards of this build
  /// (`update_required`, `WebSocketRepository.updateRequired`). It then stays `sending` and
  /// unpacked, and `failStaleSendingMessages(olderThan:)` leaves it alone until the build is
  /// accepted. One send per `AppConstants.Mediator.updateRequiredProbeInterval` is let through as a
  /// probe (`WebSocketRepository.claimUpdateRequiredProbe()`), so a mediator that takes the build
  /// again is found out without a reconnect; the rows held meanwhile go out when the refusal lifts
  /// (the outbox's release pass, which settles them to `failed` for the replay).
  func heldForUpdate() -> Bool {
    if webSocketRepository.updateRequired == nil { return false }
    if webSocketRepository.claimUpdateRequiredProbe() {
      log.debug("The mediator refused this build a while ago - sending as a probe")
      return false
    }
    log.warning(
      "The mediator refuses this build - a message stays queued until the app is updated")
    return true
  }

  /// Decides whether this send may put its first frame on the wire now. Waits up to
  /// `AppConstants.WebSocket.sendWaitForAuth` for an authenticated socket first.
  ///
  /// A dropped socket usually re-authenticates about half a second later, and a message sent in
  /// that window would go `failed` on the spot although the connection was back a moment later.
  /// The row stays `sending` and registered in `inFlight` for the whole wait, so the stale sweep
  /// leaves it alone, and the outbox, which replays only `failed` rows, cannot send it a second
  /// time. Outbox replays pass through here as well; the sweep runs only while the socket is
  /// authenticated and is cancelled when it drops, so for a replay the wait returns at once.
  ///
  /// A send that met a down socket, on arrival (`arrivedOffline`) or when its turn in the queue
  /// came, goes to the outbox without waiting when its conversation already holds an older
  /// `failed` message. The outbox replays oldest first, about two seconds after the socket
  /// authenticates, so a send that went out on the reconnect itself would overtake that backlog at
  /// the recipient: a message written after one that failed would arrive before it. Going `failed`
  /// puts it at the back of the backlog, in the order the user wrote it, which is how every send
  /// made during an outage behaved before the wait existed. A send made while the socket is up
  /// skips this check, so an old message the outbox has given up on never holds a live
  /// conversation back.
  ///
  /// The check runs once, with the conversation's send queue held. Every other send in the
  /// conversation that could leave a row `failed` is either finished and settled, or queued behind
  /// this one.
  ///
  /// A first send that finds the socket down is not settled `failed`: it stays `sending` for the
  /// connection (`holdOrFail`), so a message written offline reads as sending, not as failed. Once
  /// an older message of the conversation is held that way, the next one is held at once without
  /// waiting again, also when the socket has come back and the sweep that replays the held message
  /// has not run yet: sending first would put it ahead of the older one.
  ///
  /// - Returns: `.behindFailed` when the message belongs in the outbox behind an older failed
  ///   message, `.notConnected` when an older message is held, or the socket is still not
  ///   authenticated once the wait is over.
  func readyForWire(_ message: Message, arrivedOffline: Bool) async throws
    -> WireReadiness
  {
    let mustWait = arrivedOffline || !webSocketRepository.isConnected
    if mustWait, try await holdsOlderFailedMessage(message) {
      log.info("Socket down behind an older failed message - leaving this send to the outbox")
      return .behindFailed
    }
    if holdsOlderHeldMessage(message) {
      // The message before it waits for the connection's sweep, which replays it a moment after
      // the socket authenticates: waiting again would only queue the conversation's sends behind
      // each other, and sending first would reorder them
      log.info("Behind an older held message - holding this send too")
      return .notConnected
    }

    let connected = try await webSocketRepository.awaitConnected(
      timeoutMs: AppConstants.WebSocket.sendWaitForAuth.wholeMilliseconds)
    if !connected {
      log.error("WebSocket not connected")
    }
    return connected ? .ready : .notConnected
  }

  /// Where a send stands once the wait for the socket is over (`readyForWire`).
  enum WireReadiness {
    /// The socket is authenticated: send.
    case ready
    /// An older message of the conversation is `failed`: this one joins it, in order.
    case behindFailed
    /// The socket is still not authenticated.
    case notConnected
  }

  /// What a send does when the socket stays down. A first send stays `sending`, the dimmed bubble
  /// of a message written offline, and `heldOfflineMessages()` gives it to the outbox when a
  /// connection authenticates, so it goes out by itself in the order it was written. A replay was
  /// `failed` already and goes back to it.
  func holdOrFail(_ message: Message) async throws -> Message {
    noteResendOwed(message.id)
    let key = CodeUnitKey(message.id)
    if !firstSends.withLock({ $0.contains(key) }) { return try await markFailed(message) }
    // The socket came back as the wait ended: a hold made now could miss the connection's sweep.
    // The outbox takes a `failed` row by itself, unless an older held message of the conversation
    // is still to be replayed: this one goes out behind it, in the sweep's last read.
    if webSocketRepository.isConnected, !holdsOlderHeldMessage(message) {
      return try await markFailed(message)
    }
    heldOffline.withLock {
      $0[key] = HeldSend(conversationId: message.conversationId, timestamp: message.timestamp)
    }
    log.info("Socket down - message held for the connection")
    return message
  }

  /// Parks `message` for want of a payment token: it stays `sending`, the dimmed bubble, with the
  /// notice of its chat, and goes out again when the contact writes (`resendParked()`) or when a
  /// connection authenticates. It never reads `failed`.
  func park(_ message: Message) -> Message {
    paymentNotices?.needsSubscription(conversationID: message.conversationId)
    heldOffline.withLock {
      $0[CodeUnitKey(message.id)] = HeldSend(
        conversationId: message.conversationId, timestamp: message.timestamp)
    }
    log.info("No payment token - message parked")
    return message
  }

  /// Sends again the messages parked in the chats that have the notice, oldest first: the contact
  /// has written, which pays for the way back, or a batch has arrived. A message that is refused
  /// again stays parked. Reads the rows, so it also finds the ones a process death left.
  public func resendParked() async {
    guard let paymentNotices else { return }
    for conversationId in paymentNotices.parked().sorted() {
      guard let rows = try? await messageStore.getSendingMessages(conversationId: conversationId)
      else { continue }
      if rows.isEmpty { paymentNotices.cleared(conversationID: conversationId) }
      for row in rows where !isInFlight(row.id) {
        _ = try? await resendHeld(messageId: row.id)
      }
    }
  }

  /// Whether `message`'s conversation holds a message written before it that `holdOrFail` left
  /// `sending`.
  private func holdsOlderHeldMessage(_ message: Message) -> Bool {
    heldOffline.withLock { held in
      held.contains { id, send in
        id != CodeUnitKey(message.id)
          && KotlinText.equals(send.conversationId, message.conversationId)
          && send.timestamp < message.timestamp
      }
    }
  }

  public func heldOfflineMessages() async throws -> [Message] {
    var held: [Message] = []
    for key in heldOffline.withLock({ Array($0.keys) }) {
      // Another attempt is sending it right now
      if isInFlight(key.text) { continue }
      guard let row = try await messageStore.getMessageById(key.text),
        KotlinText.equals(row.status, MessageStatus.sending.rawValue)
      else {
        // Cancelled, deleted or settled by a receipt since: nothing to replay
        _ = heldOffline.withLock { $0.removeValue(forKey: key) }
        continue
      }
      held.append(try MessageMapper.toDomainModel(row))
    }
    return held.enumerated()
      .sorted { ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset) }
      .map(\.element)
  }

  /// Whether the chat of `conversationId` has a message parked for want of a payment token.
  func isParked(_ conversationId: String) -> Bool {
    paymentNotices?.parked().contains(conversationId) ?? false
  }

  public func resendHeld(messageId: String) async throws -> Message? {
    // The hold goes once the resend has the row: a read before that which throws, as a dropped
    // connection cancels the sweep, leaves the row held for the next one
    return try await Self.$noRateLimitHold.withValue(true) {
      try await resend(
        messageId, claimFrom: Self.flushFrom, skipIfHeld: true,
        release: {
          _ = self.heldOffline.withLock { $0.removeValue(forKey: CodeUnitKey(messageId)) }
        })
    }
  }

  public func failHeld(messageId: String) async throws {
    let key = CodeUnitKey(messageId)
    try await tracked(messageId) { holders in
      // Another attempt is sending it right now, and settles it
      guard holders == 1, heldOffline.withLock({ $0.removeValue(forKey: key) }) != nil,
        let row = try await messageStore.getMessageById(messageId)
      else { return }
      _ = try await markFailed(try MessageMapper.toDomainModel(row))
    }
  }

  /// Whether `message`'s conversation holds a `failed` message written before it.
  private func holdsOlderFailedMessage(_ message: Message) async throws -> Bool {
    try await messageStore.getFailedMessages().contains {
      KotlinText.equals($0.conversationId, message.conversationId)
        && $0.timestamp < message.timestamp
    }
  }
}
