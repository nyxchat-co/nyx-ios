import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxOnion
import NyxProtocol
import os

/// The inbound pipeline up to the decoded message: lanes, unpack, journal.
extension WebSocketManager {
  /// Queues one inbound frame for its lane (`MediatorEnvelope.lane(_:)`), tagged with the
  /// `generation` of the connection that received it: the mediator's direct frames for the control
  /// stage, everything else for the ordered main lane. The socket passes its own generation; nil,
  /// the current one, serves the tests that feed frames without a socket. Returns at once.
  func onInboundFrame(_ frame: String, generation: Int? = nil) {
    let generation = generation ?? stateLock.withLock { $0.connectionGeneration }
    let lane = MediatorEnvelope.lane(frame)
    let charge = inboundBudget.charge(chars: frame.utf16.count)
    if let lane = MediatorEnvelope.callLane(frame, missingAgeMs: CallConstants.ringTimeoutMs) {
      let call = InboundFrame(
        text: frame, generation: generation, charge: charge, callAgeMs: lane.ageMs,
        callRingID: lane.ringID)
      if !enqueue(call, on: callFrames) {
        log.error("Inbound queue closed - call frame dropped")
        charge.release()
      }
      return
    }
    if lane == .main { countQueueStep(generation: generation) }
    if !enqueue(
      InboundFrame(text: frame, generation: generation, charge: charge),
      on: lane == .control ? controlFrames : mainFrames)
    {
      log.error("Inbound queue closed - frame dropped")
      charge.release()
    }
  }

  /// Queues one queued delivery that a whistle link read from its own socket, for the ordered main
  /// lane (a `lane:"call"` frame of a mailbox link goes to the call lane instead, and is ACKed on
  /// that link), so it runs through the same decode, journal, handlers and ACK stages as the main
  /// socket's frames. `origin` settles it: it says when the link ended (the frame is dropped, left
  /// for redelivery) and it sends the ACK on the link's socket, never on the main one.
  ///
  /// - Returns: false when the pipeline is closed, and the frame was dropped.
  public func offer(_ frame: String, origin: any InboundOrigin) -> Bool {
    let generation = stateLock.withLock { $0.connectionGeneration }
    let charge = inboundBudget.charge(chars: frame.utf16.count)
    if origin.isMailbox,
      let lane = MediatorEnvelope.callLane(frame, missingAgeMs: CallConstants.ringTimeoutMs)
    {
      let call = InboundFrame(
        text: frame, generation: generation, charge: charge, origin: origin, callAgeMs: lane.ageMs)
      if enqueue(call, on: callFrames) { return true }
      log.error("Inbound queue closed - a mailbox call frame was dropped")
      charge.release()
      return false
    }
    if enqueue(
      InboundFrame(text: frame, generation: generation, charge: charge, origin: origin),
      on: mainFrames)
    {
      return true
    }
    log.error("Inbound queue closed - a whistle frame was dropped")
    charge.release()
    return false
  }

  /// Queues the end of the connection of `generation` on the control lane, behind the frames it
  /// already received there: the control stage fails that connection's waiting requests
  /// (`ControlCorrelator.onConnectionEnded(connectionID:)`) only once those frames are decoded.
  /// The mediator ACKs the `last` `account-close` page and then ends the socket, and the end can
  /// land right behind the ACK. Returns false when the lane is closed and nothing was queued.
  func endConnection(_ generation: Int) -> Bool {
    enqueue(
      InboundFrame(text: "", generation: generation, charge: nil, endsConnection: true),
      on: controlFrames)
  }

  /// True when `text` is over `AppConstants.WebSocket.maxInboundFrameBytes` in UTF-8. A character
  /// takes at least one byte, so a text with more characters than that is over without measuring,
  /// and one with fewer than a third of them is under; only the ones between pay for the measure.
  /// A binary frame arrives decoded, and malformed bytes grow to three each, so the transport's own
  /// cap is not this one.
  func isOversizedInbound(_ text: String) -> Bool {
    let limit = AppConstants.WebSocket.maxInboundFrameBytes
    let characters = text.utf16.count
    return characters > limit || (characters > limit / 3 && text.utf8.count > limit)
  }

  /// Queues `item` for the stage that reads `queue`, counted in `inboundBacklog` until that stage
  /// is done with it. A stage queues what it hands on before its own item leaves the count, so the
  /// count reaches zero only once every stage is idle.
  ///
  /// - Returns: false when the queue is closed, and `item` was dropped.
  @discardableResult
  func enqueue<Item: Sendable>(
    _ item: Item, on queue: AsyncStream<Item>.Continuation
  ) -> Bool {
    backlog.withLock { $0 += 1 }
    guard case .terminated = queue.yield(item) else { return true }
    backlog.withLock { $0 -= 1 }
    return false
  }

  /// Takes one item a stage is done with out of `inboundBacklog`.
  func settled() {
    backlog.withLock { $0 -= 1 }
  }

  /// True when `generation` belongs to a connection `disconnect()` ended.
  func isRetired(_ generation: Int) -> Bool {
    stateLock.withLock { generation < $0.retiredBelow }
  }

  /// True when the connection that carried a frame has ended: the whistle link `origin` for a
  /// frame a link offered, else the main connection of `generation`. A link's frames never end
  /// with the main socket.
  func isRetired(_ generation: Int, origin: (any InboundOrigin)?) -> Bool {
    if let origin { return origin.isRetired() }
    return isRetired(generation)
  }

  /// Starts the inbound stages: the main decode, the control decode, the dispatch and the ACK
  /// sender, each a single task, so each is sequential by construction. They idle between frames
  /// and outlive any one connection.
  func startInboundPipeline(
    main: AsyncStream<InboundFrame>,
    control: AsyncStream<InboundFrame>,
    calls: AsyncStream<InboundFrame>,
    decoded: AsyncStream<DecodedMessage>,
    acks: AsyncStream<PendingAck>
  ) {
    let tasks = [
      Task { [weak self] in
        for await frame in main {
          guard let self else { return }
          await runIsolated("decode") { try await self.decodeFrame(frame, lane: .main) }
          frame.charge?.release()
          settled()
        }
      },
      Task { [weak self] in
        for await frame in control {
          guard let self else { return }
          if frame.endsConnection {
            controlCorrelator.onConnectionEnded(connectionID: frame.generation)
            settled()
            continue
          }
          await runIsolated("control decode") {
            try await self.decodeFrame(frame, lane: .control)
          }
          frame.charge?.release()
          settled()
        }
      },
      Task { [weak self] in
        for await frame in calls {
          guard let self else { return }
          await runIsolated("call decode") { try await self.decodeCallFrame(frame) }
          frame.charge?.release()
          settled()
        }
      },
      Task { [weak self] in
        for await message in decoded {
          guard let self else { return }
          await runIsolated("dispatch") { try await self.dispatch(message) }
          message.charge?.release()
          settled()
        }
      },
      Task { [weak self] in
        for await ack in acks {
          guard let self else { return }
          await sendAckMessage(target: ack.target, generation: ack.generation)
          settled()
        }
      },
    ]
    stages.withLock { $0 = tasks }
  }

  /// Runs one pipeline step so that its failure stays with that step: a stopped stage would
  /// strand every later frame in its queue. A cancellation of the stage itself ends the step; a
  /// stray one, such as a timeout's leaking out of a handler, is logged and the stage carries on.
  /// The log names the error's type only.
  func runIsolated(_ step: String, _ body: () async throws -> Void) async {
    do {
      try await body()
    } catch is CancellationError {
      if Task.isCancelled { return }
      log.error("Inbound \(step) step raised a stray CancellationError - continuing")
    } catch {
      log.error("Inbound \(step) step failed: \(errorTypeName(error))")
    }
  }

  /// The decode stages: decodes one inbound frame of `lane` and queues the result for dispatch.
  ///
  /// A frame of a connection `disconnect()` ended is dropped before anything else; the check runs
  /// again before the store probe, after it, and before the result is queued, since the unpack and
  /// the probe suspend. Next comes the app lock's deadline check, run for its side effect only:
  /// this frame goes on whatever it returns. A frame that finds Navia closed is dropped, never
  /// counted, handed out or ACKed.
  ///
  /// A message that unpacks reaches the handlers as `InboundMessageJson.build`'s document. Navia's
  /// unpack returns a message only when its sender is proven (an authcrypt layer whose key is the
  /// `from`'s) and its `created_time` and `expires_time` are set and current, so `from` is the
  /// proven sender and the handlers check nothing of the kind.
  ///
  /// An ACK frame completes outbound waiters only when it arrived as a direct frame, without a
  /// `delivery_id`, and its `from` is the configured mediator DID; a NACK ends the waiter of the id
  /// it names with the refusal (`AckTracker.onNackReceived`). The same gate decides for the control
  /// plane: the mediator's ACK, NACK or content reply completes the control waiters of the
  /// connection it arrived on. An ACK or NACK the gate does not count is logged as a warning with
  /// its id count and a fixed reason; no line carries an id or a reply's body.
  ///
  /// A frame that fails to unpack reaches no handler, whatever it claims for itself. Its delivery
  /// is ACKed when the failure is a verdict on the frame (a fault of it, an unproven sender, and,
  /// only on an authenticated connection, an expired or not yet valid one), or when the same frame
  /// has failed in any other way on `AppConstants.WebSocket.maxTransientUnpackAttempts` deliveries
  /// while the Navia store answered reads (`settleUnpackFailure`).
  private func decodeFrame(_ frame: InboundFrame, lane: MediatorEnvelope.Lane) async throws {
    if isRetired(frame.generation, origin: frame.origin) {
      log.debug("Frame of a connection closed by disconnect - left for redelivery")
      return
    }

    // Past the deadline it locks, and the close then retires this connection. This frame goes on
    // whatever it returns, as main-lane deliveries are stored and receipted until the close.
    _ = lockDeadlineCheck.lockIfDeadlinePassed()

    let message = frame.text
    if message.utf8.starts(with: Self.authFailurePrefix.utf8) {
      // Plain-text rejection from the mediator, sent right before it closes the socket.
      log.error("MEDIATOR REJECTED AUTHENTICATION")
      isConnectedState.set(false)
      return
    }

    let envelope = MediatorEnvelope.parse(message)
    if lane == .control && envelope.isQueuedShape {
      // A queued delivery whose top-level key the lane classifier could not read, spelled with
      // escapes. It is decoded on the main lane, whose checks run again there.
      log.debug("Queued delivery on the control lane - handed to the main lane")
      enqueue(
        InboundFrame(
          text: frame.text, generation: frame.generation, charge: frame.charge?.transfer(),
          origin: frame.origin),
        on: mainFrames)
      return
    }

    switch try await navia.unpackIfOpen(envelope.payload) {
    case .unpacked(let unpacked) where unpacked.msgType.hasPrefix(Self.callTypePrefix):
      // A navia-call message arrives on the call lane only: on the main lane it is ACKed and
      // dropped, with nothing stored and nothing sent back (`docs/protocols/calls.md`, "The call
      // protocol `navia-call/1.0`").
      inboundLog.warning("A call signal on the main lane - dropped")
      if let ackTarget = MediatorEnvelope.ackTarget(deliveryID: envelope.deliveryID) {
        enqueue(
          DecodedMessage(
            handlerJSON: "", messageID: nil, senderDID: nil, frameDigest: nil,
            ackTarget: ackTarget, generation: frame.generation, transportOnly: true,
            charge: frame.charge?.transfer(), origin: frame.origin),
          on: decodedMessages)
      }
    case .unpacked(let unpacked):
      // A delivery addressed to a whistle account is handled only when it came on that account's
      // link, and one that came on a link only when it is addressed to that account alone:
      // whichever way it crosses, it is settled like an unpackable frame
      switch try await crossesSockets(origin: frame.origin, to: unpacked.to) {
      case .some(true):
        settleCrossSocket(envelope: envelope, frame: frame)
      case .some(false):
        decoded(unpacked, envelope: envelope, frame: frame)
      case nil:
        // Not a fault of the frame: Navia was closed after it unpacked
        log.debug("Navia closed - frame left for redelivery")
      }
    case .naviaClosed:
      // Not a fault of the frame: Navia was closed, by the app lock or a logout, and is never
      // reopened from here. Nothing is handed out, counted or ACKed.
      log.debug("Navia closed - frame left for redelivery")
    case .failed(let failure):
      try await undecodable(failure, envelope: envelope, frame: frame)
    }
  }

  /// Whether a delivery that arrived on `origin` (nil for the main socket) and is addressed to `to`
  /// crosses sockets: a main-socket delivery that names a whistle account, or a link delivery whose
  /// recipients are not exactly its own account.
  ///
  /// - Returns: nil when Navia is closed, and the main socket's recipients cannot be told apart.
  /// - Throws: what keeps the registry from being read; the frame is then left unsettled.
  private func crossesSockets(origin: (any InboundOrigin)?, to: [String]) async throws -> Bool? {
    if let origin { return to != [origin.whistleDid] }
    for did in to {
      switch try await navia.whistleVerdictIfOpen(did) {
      case .whistle: return true
      case .notWhistle: continue
      case .naviaClosed: return nil
      }
    }
    return false
  }

  /// Settles a delivery that `crossesSockets(origin:to:)`, the way an unpackable frame is settled:
  /// ACKed by its delivery id behind the handlers of the messages ahead of it, with no journal row
  /// and no handler. The ACK goes to the delivery's own origin. A frame with no delivery id has
  /// nothing to ACK.
  private func settleCrossSocket(envelope: MediatorEnvelope.Inbound, frame: InboundFrame) {
    inboundLog.warning("A delivery crossed sockets - settled without a handler")
    if isRetired(frame.generation, origin: frame.origin) {
      log.debug("Frame of a connection closed by disconnect - left for redelivery")
      return
    }
    guard let ackTarget = MediatorEnvelope.ackTarget(deliveryID: envelope.deliveryID) else {
      return
    }
    enqueue(
      DecodedMessage(
        handlerJSON: "", messageID: nil, senderDID: nil, frameDigest: nil, ackTarget: ackTarget,
        generation: frame.generation, transportOnly: true, charge: frame.charge?.transfer(),
        origin: frame.origin),
      on: decodedMessages)
  }

  /// Settles the mediator's ACKs, NACKs and replies, and queues `unpacked` for dispatch.
  func decoded(
    _ unpacked: UnpackedMessage, envelope: MediatorEnvelope.Inbound, frame: InboundFrame
  ) {
    inboundLog.info("DIDCOMM MESSAGE UNPACKED")
    inboundLog.info("  Type: \(unpacked.msgType)")
    inboundLog.debug("  To: \(unpacked.to.count) recipient(s)")
    // A frame has unpacked, so whatever the clock said of the last one is over.
    clockFaultState.set(false)

    // Exact match: types such as feedback/acknowledge would otherwise be taken for ACKs and never
    // acknowledged back.
    let isAck = Self.same(unpacked.msgType, MediatorPlaintext.typeAck)
    let isNack = Self.same(unpacked.msgType, MediatorPlaintext.typeNack)

    // Why this frame is not the mediator's own direct frame, or nil when it is
    let notFromMediator: String? =
      if envelope.deliveryID != nil {
        "arrived as a queued delivery"
      } else if !Self.same(unpacked.from, endpoint.mediatorDID) {
        "sender is not the mediator"
      } else {
        nil
      }

    // Resolved here, ahead of the dedupe and apart from the handlers, so an ACK that repeats ids
    // still waited on always reaches its waiter. Only the mediator's own ACK counts.
    if isAck {
      let ackedIDs = MediatorEnvelope.ackIDs(unpacked.body)
      if let notFromMediator {
        inboundLog.warning("ACK ignored: \(notFromMediator) (\(ackedIDs.count) id(s))")
      } else {
        // Before the waiter completes, so the session is there when the AUTH resumes
        keepSessionOfAuthAck(generation: frame.generation, ackedIDs: ackedIDs, body: unpacked.body)
        let matched = ackTracker.onAckReceived(ackedIDs)
        let requests = controlCorrelator.onAck(connectionID: frame.generation, ids: ackedIDs)
        inboundLog.info(
          "ACK received from server - \(ackedIDs.count) id(s), \(matched) matched a pending send, \(requests) a control request"
        )
      }
    } else if isNack {
      let nack = MediatorDirectFrame.nackOf(unpacked.body)
      if let notFromMediator {
        inboundLog.warning("NACK ignored: \(notFromMediator) (\(nack.ids.count) id(s))")
      } else {
        let requests = controlCorrelator.onNack(
          connectionID: frame.generation, ids: nack.ids, code: nack.code,
          retryAfterSeconds: nack.retryAfterSeconds)
        let sends = ackTracker.onNackReceived(
          nack.ids, code: nack.code, retryAfterSeconds: nack.retryAfterSeconds)
        inboundLog.info(
          "NACK received from the mediator - \(nack.code.rawValue), \(nack.ids.count) id(s), \(requests) matched a control request, \(sends) a pending send"
        )
      }
    } else if notFromMediator == nil, Self.same(unpacked.msgType, CallRelay.typeRingDismissed) {
      // The main socket's alone: no offer that asks for one goes out on another
      if frame.origin == nil, let requestID = MediatorDirectFrame.requestIDOf(unpacked.body) {
        ringDismissedHandler.withLock { $0 }?(frame.generation, requestID)
      }
    } else if notFromMediator == nil {
      if let requestID = MediatorDirectFrame.requestIDOf(unpacked.body) {
        let requests = controlCorrelator.onReply(
          connectionID: frame.generation, requestID: requestID, type: unpacked.msgType,
          body: unpacked.body)
        inboundLog.info(
          "Content reply received from the mediator - \(requests) matched a control request")
      } else {
        inboundLog.warning("Direct mediator frame that answers no request - dropped")
      }
    }

    // Transport only: no row, no handler, and no ACK but by a delivery id
    let transportOnly = isAck || isNack || notFromMediator == nil

    // A link's frames are read by its own clock estimate and do not feed the main connection's
    let receivedAt = envelope.receivedAt.map { sentAt in
      let now = wallClock.currentTimeMillis
      return frame.origin?.onDeviceClock(sentAt, now: now)
        ?? clockOffset(of: frame.generation).adjust(sentAt, now: now)
    }
    let frameDigest = FrameDigest.of(envelope.redeliveryKey)

    // A peer frame in the ratchet stays sealed here: it is opened in the journal transaction
    // (`admit(_:candidate:)`), so the session blob and the journal row commit together
    let sealed = ratchetFrame(of: unpacked, frameDigest: frameDigest, transportOnly: transportOnly)
    let handlerJSON =
      if sealed != nil {
        ""
      } else {
        InboundMessageJson.render(
          InboundMessageJson.build(
            id: unpacked.id, type: unpacked.msgType, from: unpacked.from, to: unpacked.to,
            body: unpacked.body, receivedAt: receivedAt,
            channel: ratchet != nil ? InboundChannel.bare : nil,
            createdTime: ratchet != nil ? Int64(clamping: unpacked.createdTime) : nil))
      }

    // The mediator's own frames are never ACKed, whatever their type: the mediator ACKs our ACK,
    // and answering that would loop. An ACK- or NACK-typed queued delivery is ACKed by its
    // delivery id alone, never the inner-id fallback.
    let ackTarget: String?
    if transportOnly {
      ackTarget = MediatorEnvelope.ackTarget(deliveryID: envelope.deliveryID)
      if ackTarget != nil {
        inboundLog.debug(
          "Transport frame delivered as a queued delivery - settled by its delivery id")
      } else {
        inboundLog.debug("Direct frame - not ACKed")
      }
    } else {
      let kind = envelope.deliveryID != nil ? "delivery_id" : "message id"
      inboundLog.debug("ACK queued behind the handlers (\(kind))")
      ackTarget = MediatorEnvelope.ackTarget(
        deliveryID: envelope.deliveryID, innerMessageID: unpacked.id)
    }

    if isRetired(frame.generation, origin: frame.origin) {
      log.debug("Frame of a connection closed by disconnect - left for redelivery")
      return
    }
    enqueue(
      DecodedMessage(
        handlerJSON: handlerJSON, messageID: unpacked.id, senderDID: unpacked.from,
        frameDigest: frameDigest, ackTarget: ackTarget,
        generation: frame.generation, transportOnly: transportOnly,
        charge: frame.charge?.transfer(), type: unpacked.msgType, ratchetFrame: sealed,
        receivedAt: receivedAt, origin: frame.origin),
      on: decodedMessages)
  }

  /// The sealed `RatchetFrame` of `unpacked` when it is a peer frame of type
  /// `navia-ratchet/1.0/msg`, and nil for every other message. A ratchet frame whose body is not
  /// `{v: 1, ct}` carries nothing to open: it comes back with an empty ciphertext, which
  /// `admit(_:candidate:)` settles as malformed rather than hand to a handler. Without the ratchet
  /// layer (`ratchet` nil) no frame is a ratchet frame.
  func ratchetFrame(
    of unpacked: UnpackedMessage, frameDigest: String, transportOnly: Bool
  ) -> RatchetFrame? {
    guard ratchet != nil, !transportOnly, unpacked.msgType == RatchetWire.typeMsg,
      let ourDid = unpacked.to.first
    else { return nil }
    return RatchetFrame(
      ourDid: ourDid, peerDid: unpacked.from, to: unpacked.to,
      ct: RatchetWire.ct(ofOuterBody: unpacked.body) ?? Data(), frameDigest: frameDigest,
      createdTimeSeconds: Int64(clamping: unpacked.createdTime),
      devices: RatchetWire.devices(ofOuterBody: unpacked.body))
  }

  /// Settles a frame that failed to unpack with `failure`. The frame goes no further: no handler
  /// sees a frame Navia did not unpack, whatever it claims for itself. Only its delivery's ACK is
  /// left, queued behind the handlers of the messages ahead of it like every ACK.
  private func undecodable(
    _ failure: MediatorUnpackFailure, envelope: MediatorEnvelope.Inbound, frame: InboundFrame
  ) async throws {
    // The name only: a failure's message can carry ids, DIDs or text quoted from the frame.
    inboundLog.error("UNPACKING FAILED: \(failure.name)")
    Diag.event(.recvDecryptFail, (.err, failure.diagErr))

    if isRetired(frame.generation, origin: frame.origin) {
      log.debug("Frame of a connection closed by disconnect - left for redelivery")
      return
    }
    let ackTarget = try await settleUnpackFailure(
      failure, envelope: envelope, generation: frame.generation, origin: frame.origin)
    if isRetired(frame.generation, origin: frame.origin) {
      log.debug("Frame of a connection closed by disconnect - left for redelivery")
      return
    }
    guard let ackTarget else { return }
    enqueue(
      DecodedMessage(
        handlerJSON: "", messageID: nil, senderDID: nil, frameDigest: nil, ackTarget: ackTarget,
        generation: frame.generation, transportOnly: true, charge: frame.charge?.transfer(),
        origin: frame.origin),
      on: decodedMessages)
  }

  /// Keeps the session in `body`, the body of the mediator's own ACK naming `ackedIDs` that arrived
  /// on the connection of `generation`, when that ACK answers the AUTH of the current connection.
  /// The first such ACK is the one kept.
  private func keepSessionOfAuthAck(generation: Int, ackedIDs: [String], body: String) {
    let authID: String? = stateLock.withLock { state in
      guard let auth = state.connectionAuth, auth.generation == generation,
        state.connectionGeneration == generation, !auth.ackSeen
      else { return nil }
      return auth.authMessageID
    }
    guard let authID, ackedIDs.contains(where: { Self.same($0, authID) }) else { return }
    let session = MediatorDirectFrame.sessionOf(
      body, aheadMillis: clockOffset(of: generation).aheadMillis)
    stateLock.withLock { state in
      guard var auth = state.connectionAuth, auth.generation == generation,
        Self.same(auth.authMessageID, authID), !auth.ackSeen
      else { return }
      auth.ackSeen = true
      auth.session = session
      state.connectionAuth = auth
    }
  }

  /// What a frame that failed to unpack with `failure` is ACKed by: its delivery id when the frame
  /// is settled, or nil to leave it for the mediator to redeliver.
  ///
  /// Only a frame with a delivery id is counted, since only such a frame can ever be ACKed. A fault
  /// of the frame, and an unproven sender, are settled at once. An expired or not yet valid frame is
  /// a verdict of this device's clock: it is counted in `timeDropped` (a direct frame too) and
  /// raises `clockFault` when the connection is authenticated or the frame is a direct one, and a
  /// delivery is settled only on an authenticated connection (`authenticatedOn(_:)`) whose clock
  /// has not been set since the AUTH (`clockMovedSinceAuth(_:)`). The mediator's AUTH ACK is
  /// stamped with its own time, so a phone whose clock is a day or more off fails that unpack and
  /// never authenticates, and ACKing the queue it is handed meanwhile would delete messages the
  /// mediator holds safely; before the AUTH ACK is accepted such a delivery stays unACKed. So does
  /// one that arrives after the clock was set on a live connection, and that connection is
  /// redialled, whose AUTH proves the clock again. Every other failure is counted only once the store answers a
  /// read (`storeAnswersReads()`): Navia reports a key-store failure the same way, and while the
  /// store is down every frame fails like this, so such a failure is left uncounted. The store
  /// probe suspends, so a `disconnect()` can retire the frame's connection while it runs; such a
  /// frame is left uncounted too.
  private func settleUnpackFailure(
    _ failure: MediatorUnpackFailure, envelope: MediatorEnvelope.Inbound, generation: Int,
    origin: (any InboundOrigin)?
  ) async throws -> String? {
    let deliveryID = MediatorEnvelope.ackTarget(deliveryID: envelope.deliveryID)
    if failure.kind == .timeVerdict {
      // Counted before the delivery id is looked at, so the mediator's own direct frames that fail
      // the same way (its AUTH ACK first among them) show in the count too
      let dropped = timeDropped.withLock { count in
        count += 1
        return count
      }
      Diag.event(.recvDrop, (.reason, Diag.dropClock))
      // A link offers frames only once it is authenticated, and the main socket's anchor says
      // nothing of its clock
      let authenticated = origin != nil || authenticatedOn(generation)
      if authenticated || deliveryID == nil { clockFaultState.set(true) }
      let clockMoved = origin == nil && authenticated && clockMovedSinceAuth(generation)
      if let deliveryID, authenticated, !clockMoved {
        inboundLog.warning(
          "Frame dropped on this device's clock (\(dropped) so far) - ACKed by its delivery_id")
        return deliveryID
      }
      if clockMoved {
        inboundLog.warning(
          "Frame refused on this device's clock (\(dropped) so far) - "
            + "the clock was set since the AUTH, left for redelivery on a new connection")
        stateLock.withLock { state in
          forceReconnectLocked(
            &state, expectedGeneration: generation, reason: "Clock set since the AUTH",
            cancelSocket: false)
        }
        return nil
      }
      inboundLog.warning(
        "Frame refused on this device's clock (\(dropped) so far) - "
          + (deliveryID == nil
            ? "a direct frame, nothing to ACK"
            : "connection not authenticated, left for redelivery"))
      return nil
    }
    guard let deliveryID else { return nil }
    if failure.kind == .frameFault {
      inboundLog.warning(
        "ACK queued behind the handlers for an unpackable delivery (delivery_id)")
      return deliveryID
    }
    guard try await storeAnswersReads() else {
      inboundLog.debug("Key store unavailable; frame left for redelivery, uncounted")
      return nil
    }
    // decodeFrame drops a retired frame on its next check.
    if isRetired(generation, origin: origin) { return nil }
    return countTransientUnpackFailure(envelope, deliveryID: deliveryID)
  }

  /// Whether the wall clock has run away from the monotonic one by more than
  /// `AppConstants.WebSocket.clockMovedAfterAuth` since the AUTH of the connection of `generation`
  /// was accepted: only a clock set by hand does that. False when that connection has no anchor.
  private func clockMovedSinceAuth(_ generation: Int) -> Bool {
    guard
      let anchor = stateLock.withLock({ $0.authAnchor }),
      anchor.generation == generation
    else { return false }
    let wallElapsed = wallClock.currentTimeMillis - anchor.wallMillis
    let monotonicElapsed = (wallClock.monotonicNow - anchor.monotonic).wholeMilliseconds
    let moved = AppConstants.WebSocket.clockMovedAfterAuth.wholeMilliseconds
    return abs(wallElapsed - monotonicElapsed) > moved
  }

  /// Whether the connection of `generation` is the current one and has completed its AUTH.
  func authenticatedOn(_ generation: Int) -> Bool {
    isConnectedState.value && stateLock.withLock { $0.connectionGeneration == generation }
  }

  /// Records a transient unpack failure of the frame `envelope` carries and returns `deliveryID`
  /// once that frame has failed on `AppConstants.WebSocket.maxTransientUnpackAttempts`
  /// deliveries, or nil to leave it for redelivery.
  private func countTransientUnpackFailure(
    _ envelope: MediatorEnvelope.Inbound, deliveryID: String
  ) -> String? {
    let failures = unpackAttempts.record(envelope.redeliveryKey)
    guard failures >= AppConstants.WebSocket.maxTransientUnpackAttempts else {
      inboundLog.debug(
        "Frame left for redelivery after \(failures) transient unpack failure(s)")
      return nil
    }
    inboundLog.warning(
      "ACK queued behind the handlers for a frame that failed to unpack on \(failures) deliveries (\(unpackAttempts.size) frame(s) counted)"
    )
    return deliveryID
  }

  /// True when the Navia store serves a read, false when it is down: reads an entry the app keeps
  /// absent, on an open Navia only. Any failure, a closed Navia included, counts as a store that
  /// is down.
  private func storeAnswersReads() async throws -> Bool {
    do {
      _ = try await navia.getIfOpen(
        category: AppConstants.WebSocket.storeProbeCategory,
        key: AppConstants.WebSocket.storeProbeKey)
      return true
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      inboundLog.warning(
        "Store probe failed (\(errorTypeName(error))); frame left for redelivery, uncounted"
      )
      return false
    }
  }
}

extension WebSocketManager {
  /// The namespace of the call protocol (`CallConstants.typePrefix`, without its version).
  static let callTypePrefix = "https://didcomm.org/navia-call/"

  /// Sets what receives the call lane's deliveries: the call inbox. A delivery that arrives while
  /// none is set is ACKed and dropped, as a signal for a device that cannot take calls. `dropped`
  /// hears of the ring whose frame is settled without reaching the handler.
  public func setCallHandler(
    _ handler: (@Sendable (CallLaneDelivery) async -> Void)?,
    dropped: (@Sendable (CallLaneDrop) async -> Void)? = nil
  ) {
    callHandler.withLock { $0 = handler }
    callDropHandler.withLock { $0 = dropped }
  }

  /// Takes the mediator's `call-ring-dismissed`: the connection it came on and the id of the offer
  /// relay it names (`docs/protocols/calls.md`, "Ring dismiss").
  public func setRingDismissedHandler(_ handler: (@Sendable (Int, String) -> Void)?) {
    ringDismissedHandler.withLock { $0 = handler }
  }

  private func tellDropped(_ ringID: String?, from: String? = nil, to: String? = nil) async {
    guard let ringID, let handler = callDropHandler.withLock({ $0 }) else { return }
    await handler(CallLaneDrop(ringID: ringID, from: from, to: to))
  }

  /// Decodes one call-lane frame: unpacks it on the open Navia, ACKs its delivery id at once, and
  /// hands the message and its queue age to the call handler. An unpack that fails settles the
  /// frame, since a call signal that cannot be read is not worth a redelivery; a closed Navia
  /// leaves it for redelivery, as on the main lane.
  func decodeCallFrame(_ frame: InboundFrame) async throws {
    if isRetired(frame.generation, origin: frame.origin) { return }
    _ = lockDeadlineCheck.lockIfDeadlinePassed()
    let envelope = MediatorEnvelope.parse(frame.text)
    guard let ackTarget = MediatorEnvelope.ackTarget(deliveryID: envelope.deliveryID) else {
      return
    }
    switch try await navia.unpackIfOpen(envelope.payload) {
    case .unpacked(let unpacked):
      switch try await callRecipientVerdict(origin: frame.origin, to: unpacked.to) {
      case .some(.ok):
        break
      case .some(let drop):
        inboundLog.warning(drop.logLine)
        launchAck(ackTarget, generation: frame.generation, origin: frame.origin)
        // A ring id comes on the main socket only, where this is a mailbox's signal
        await tellDropped(frame.callRingID, from: unpacked.from, to: unpacked.to.first)
        return
      case nil:
        log.debug("Navia closed - call frame left for redelivery")
        return
      }
      launchAck(ackTarget, generation: frame.generation, origin: frame.origin)
      let handler = callHandler.withLock { $0 }
      guard let handler else { return }
      await handler(
        CallLaneDelivery(
          deliveryID: ackTarget, ageMs: frame.callAgeMs ?? CallConstants.ringTimeoutMs,
          ringID: frame.callRingID, message: unpacked,
          originDid: frame.origin?.whistleDid))
    case .naviaClosed:
      log.debug("Navia closed - call frame left for redelivery")
    case .failed:
      inboundLog.warning("A call frame did not unpack - settled")
      launchAck(ackTarget, generation: frame.generation, origin: frame.origin)
      await tellDropped(frame.callRingID)
    }
  }

  /// Why a call-lane signal is settled without a handler.
  enum CallDrop {
    case ok
    case notForLink
    case mailboxOnMain

    var logLine: String {
      switch self {
      case .ok: ""
      case .notForLink: "A call signal on a mailbox link is not addressed to it - settled"
      case .mailboxOnMain: "A call signal for a mailbox came on the main socket - settled"
      }
    }
  }

  /// A call signal is valid on a mailbox link only when addressed to that link's DID alone, and on
  /// the main socket only when it names no whistle or mailbox account.
  ///
  /// - Returns: nil when Navia is closed and the main socket's recipients cannot be told apart.
  private func callRecipientVerdict(origin: (any InboundOrigin)?, to: [String]) async throws
    -> CallDrop?
  {
    if let origin { return to == [origin.whistleDid] ? .ok : .notForLink }
    for did in to {
      switch try await navia.whistleVerdictIfOpen(did) {
      case .whistle: return .mailboxOnMain
      case .notWhistle: continue
      case .naviaClosed: return nil
      }
    }
    return .ok
  }
}

/// A ring's frame of the main socket that is settled without reaching the call handler. It carries
/// the id the ring's wake names, and the parties when the frame could be read.
public struct CallLaneDrop: Sendable, Equatable {
  public let ringID: String
  public let from: String?
  public let to: String?

  public init(ringID: String, from: String? = nil, to: String? = nil) {
    self.ringID = ringID
    self.from = from
    self.to = to
  }
}

/// One delivery of the call lane (`docs/protocols/calls.md`, "Mediator control plane"): the message
/// Navia unpacked, with its proven sender, and the time it sat in the mediator's queue, which the
/// mediator measured on its own clock.
public struct CallLaneDelivery: Sendable {
  public let deliveryID: String
  public let ageMs: Int64
  /// The id the wake of this ring names, on a delivery of the main socket that has one.
  public let ringID: String?
  public let message: UnpackedMessage
  /// The mailbox DID of the link the frame came on; nil for the main socket.
  public let originDid: String?

  public init(
    deliveryID: String, ageMs: Int64, ringID: String? = nil, message: UnpackedMessage,
    originDid: String? = nil
  ) {
    self.deliveryID = deliveryID
    self.ageMs = ageMs
    self.ringID = ringID
    self.message = message
    self.originDid = originDid
  }
}
