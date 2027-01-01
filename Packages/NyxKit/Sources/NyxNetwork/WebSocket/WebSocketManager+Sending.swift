import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxOnion
import NyxProtocol
import os

/// Every write to the socket.
extension WebSocketManager {
  /// Writes `frame`, a peer message packed by `NaviaManager.packRouted`, without waiting for the
  /// mediator's answer: for the courtesy frames a message handler sends from the ordered inbound
  /// path.
  ///
  /// - Throws: `WebSocketSendError.notConnected` when the socket is not authenticated, as the
  ///   mediator drops frames from a DID it has not registered yet; `.notEnqueued` when the socket
  ///   refuses the frame (closing, or its queue full); `FrameTooLargeError` for a frame over the
  ///   frame budget, which is not written and leaves the connection as it is.
  public func sendRoutedUnconfirmed(_ frame: RoutedFrame) throws {
    guard let socket = stateLock.withLock({ $0.socket }), isConnectedState.value else {
      throw WebSocketSendError.notConnected
    }
    log.debug("SENDING MESSAGE - Length: \(frame.frame.utf16.count)")
    // Throwing lets the repository mark the message failed, so the outbox replays it on the next
    // authenticated connection.
    guard try writeFrame(socket, frame.frame) else {
      log.error("Error sending message (\(WebSocketSendError.notEnqueued))")
      throw WebSocketSendError.notEnqueued
    }
    log.info("Message sent successfully")
  }

  /// Writes `frame`, a packed control frame, on the connection `connectionID` and on no other: the
  /// frame carries that connection's nonce. The check and the write run under the state lock, so
  /// no redial or `disconnect()` lands between them.
  ///
  /// - Returns: false, with nothing written, when `connectionID` is not the current connection,
  ///   no connection is wanted, its socket is gone or it is not authenticated; otherwise what the
  ///   socket's `send` returns.
  /// - Throws: `FrameTooLargeError` for a frame over the frame budget, with nothing written.
  public func sendOnConnection(_ connectionID: Int, frame: String) throws -> Bool {
    try stateLock.withLock { state throws(FrameTooLargeError) -> Bool in
      guard let socket = state.socket, !state.intentionalDisconnect || state.closeExpected,
        state.connectionGeneration == connectionID, isConnectedState.value
      else {
        log.debug("Control frame not written - its connection is gone")
        return false
      }
      return try writeFrame(socket, frame)
    }
  }

  /// Writes `frames`, peer messages packed by `NaviaManager.packRouted`, onto the authenticated
  /// socket back to back, with no frame from any other sender between them, and waits for the
  /// mediator's answer to each of them, for `timeout` at most.
  ///
  /// Every forward gets an ACK or a NACK that names its id (`docs/protocols/whistles.md`,
  /// "Transport: one socket over Tor per whistle"): the waiter of each `RoutedFrame.ackId` is
  /// registered before anything is written, so an answer that lands before the write returns still
  /// finds it, and the answers are awaited side by side, so a batch waits for the slowest of them
  /// and not for the sum. An ACK says the mediator queued the frame, a NACK that it refused it and
  /// why (`AckResult.nacked`); a NACKed forward had no effect. A NACK of `update_required` raises
  /// `updateRequired`, and an ACK clears it.
  ///
  /// The frames are measured against the frame budget before the first is written, so a batch with
  /// one over it writes nothing. A socket that is not authenticated writes nothing and answers
  /// `.notConnected` for each frame; one that refuses a later frame answers it, and those behind
  /// it, the same. A drop or redial of the socket fails the wait at once (`.failed`). Any result
  /// other than `.acked` and `.nacked` leaves the outcome unknown, so a caller that retries must be
  /// safe to repeat.
  ///
  /// - Returns: the outcome of each of `frames`, in order.
  /// - Throws: `FrameTooLargeError` when a frame is over the budget, with nothing written;
  ///   `CancellationError` when the calling task is cancelled.
  public func sendRouted(
    frames: [RoutedFrame],
    timeout: Duration = AppConstants.WebSocket.sendConfirmTimeout
  ) async throws -> [AckResult] {
    if frames.isEmpty { return [] }
    guard let socket = stateLock.withLock({ $0.socket }), isConnectedState.value else {
      log.warning("Cannot send a routed frame - socket not ready")
      return frames.map { _ in .notConnected }
    }
    let wire = frames.map(\.frame)
    for frame in wire { try checkFrameBudget(frame) }

    // Register before sending: the answer can land before the write returns.
    let waiters = frames.map { ($0.ackId, ackTracker.register($0.ackId)) }
    defer { for (ackID, _) in waiters { ackTracker.unregister(ackID) } }
    let reached = try writeFrames(socket, wire)
    if reached < frames.count {
      log.warning(
        "Socket took \(reached) of \(frames.count) routed frame(s) (closing or queue full)")
    }
    let outcomes = try await withThrowingTaskGroup(of: (Int, AckResult).self) { group in
      for (index, (ackID, waiter)) in waiters.enumerated() {
        group.addTask { [self] in
          guard index < reached else { return (index, .notConnected) }
          return (
            index,
            try await awaitAnswer(
              ackID, waiter, timeout: timeout, destination: frames[index].destination)
          )
        }
      }
      var results = [AckResult](repeating: .notConnected, count: waiters.count)
      for try await (index, result) in group { results[index] = result }
      return results
    }
    for outcome in outcomes {
      let err: Int
      switch outcome {
      case .acked: continue
      case .notConnected: err = 0
      case .timedOut: err = 1
      case .failed: err = 2
      case .nacked(let code, _): err = 3 + Diag.nack(code)
      case .unpaidAgain: err = 3 + Diag.nack(.paymentRequired)
      }
      Diag.event(.sendFail, (.kind, 0), (.err, err), (.route, DiagRoute.main))
    }
    noteForwardOutcomes(outcomes)
    return outcomes
  }

  /// Waits up to `timeout` for `waiter`, the waiter `ackTracker` holds for `messageID`, to be
  /// answered: `.acked` for the mediator's ACK, `.nacked` for its NACK, `.timedOut` when neither
  /// came, `.failed` when the socket dropped first.
  private func awaitAnswer(
    _ messageID: String, _ waiter: AsyncOneShot<AckWait>, timeout: Duration,
    destination: String? = nil
  ) async throws -> AckResult {
    let answer = try await withTimeoutOrNil(timeout, clock: clock) { try await waiter.value() }
    switch answer {
    case .acked:
      log.info("ACK matched for a message")
      return .acked
    case .nacked(let code, let retryAfterSeconds, let closed):
      log.warning("NACK matched for a message: \(code.rawValue)")
      // Before the caller acts on the refusal: it must find the device left out
      if closed, let destination { await closedDestination(destination) }
      return .nacked(code: code, retryAfterSeconds: retryAfterSeconds)
    case .failed(let reason):
      return .failed(reason: reason)
    case nil:
      log.warning("ACK timeout after \(Self.milliseconds(timeout))ms for a message")
      return .timedOut
    }
  }

  /// Whether a send may go to the mediator now although `updateRequired` is set: true when it is
  /// not set, and, while it is, for one caller per `AppConstants.Mediator.updateRequiredProbeInterval`
  /// after it was raised or last probed. A probe the mediator ACKs clears `updateRequired`
  /// (`noteForwardOutcomes(_:)`); one it NACKs raises it again and holds the sends for another
  /// interval.
  public func claimUpdateRequiredProbe() -> Bool {
    if updateRequiredState.value == nil { return true }
    let now = wallClock.currentTimeMillis
    let interval = Self.milliseconds(AppConstants.Mediator.updateRequiredProbeInterval)
    return stateLock.withLock { state in
      guard now - state.updateRequiredProbedAtMillis >= interval else { return false }
      state.updateRequiredProbedAtMillis = now
      return true
    }
  }

  /// Moves `updateRequired` by what the mediator answered the forwards of a send: a NACK of
  /// `update_required` raises it, naming the `min_client` of the connection's session when the
  /// session named one, and an ACK means the mediator takes this build's forwards, so it clears.
  private func noteForwardOutcomes(_ outcomes: [AckResult]) {
    let refused = outcomes.contains {
      if case .nacked(.updateRequired, _) = $0 { return true }
      return false
    }
    if refused {
      stateLock.withLock { state in
        let minClient = state.connectionAuth?.session?.minClient
        state.updateRequiredProbedAtMillis = wallClock.currentTimeMillis
        updateRequiredState.set(UpdateRequired(minClient: minClient.flatMap { $0 > 0 ? $0 : nil }))
        scheduleReleaseProbeLocked(&state, generation: state.connectionGeneration)
      }
      log.warning("The mediator refuses this build's forwards - an update is required")
    } else if outcomes.contains(.acked) {
      updateRequiredState.set(nil)
    }
  }

  /// Registers the waiter, writes `packedMessage` onto `socket` and waits up to `timeout` for the
  /// answer to `messageID`: the liveness probe, which the mediator answers by the id of its
  /// plaintext.
  func sendAndAwaitAck(
    socket: (any WebSocketTransport)?,
    messageID: String,
    packedMessage: String,
    timeout: Duration
  ) async throws -> AckResult {
    if !isConnectedState.value {
      log.warning("Cannot send a message - socket not ready")
      return .notConnected
    }

    // Register before sending: the ACK can land before the send returns.
    let waiter = ackTracker.register(messageID)
    defer { ackTracker.unregister(messageID) }
    guard let socket else { return .notConnected }
    let sent: Bool
    do {
      sent = try writeFrame(socket, packedMessage)
    } catch {
      // Reported by the budget check. Nothing was written.
      return .failed(reason: error.message)
    }
    if !sent {
      log.warning("Socket refused a message (closing or queue full)")
      return .notConnected
    }
    return try await awaitAnswer(messageID, waiter, timeout: timeout)
  }

  /// Hands `frame` to `socket` under the write lock, after the frame budget. Every frame the app
  /// writes goes through here.
  ///
  /// - Returns: what the socket's `send` returns.
  /// - Throws: `FrameTooLargeError` for a frame over `AppConstants.WebSocket.maxFrameBytes` in
  ///   UTF-8: nothing of it is written, and the connection is left as it is.
  func writeFrame(_ socket: any WebSocketTransport, _ frame: String)
    throws(FrameTooLargeError) -> Bool
  {
    try checkFrameBudget(frame)
    return writeLock.withLock { socket.send(frame) }
  }

  /// Writes `frames` onto `socket` in order, with no other frame between them. Every frame is
  /// measured against the budget first, so a batch with one frame over it writes nothing. The
  /// writes stop at the first frame the socket refuses.
  ///
  /// - Returns: how many of `frames`, from the first, the socket took.
  private func writeFrames(_ socket: any WebSocketTransport, _ frames: [String])
    throws(FrameTooLargeError) -> Int
  {
    for frame in frames { try checkFrameBudget(frame) }
    return writeLock.withLock {
      var written = 0
      for frame in frames {
        guard socket.send(frame) else { break }
        written += 1
      }
      return written
    }
  }

  /// Refuses `frame` when it is over the frame budget, reported in one error line that carries the
  /// two sizes only, as a frame names its recipient and carries a message.
  private func checkFrameBudget(_ frame: String) throws(FrameTooLargeError) {
    let frameBytes = Int64(frame.utf8.count)
    let limitBytes = Int64(AppConstants.WebSocket.maxFrameBytes)
    guard frameBytes > limitBytes else { return }
    let refused = FrameTooLargeError(frameBytes: frameBytes, limitBytes: limitBytes)
    log.error("Not sent: \(refused.message)")
    throw refused
  }
}
