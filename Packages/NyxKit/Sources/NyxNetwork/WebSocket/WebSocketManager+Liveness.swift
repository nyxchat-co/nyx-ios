import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxOnion
import NyxProtocol
import os

/// The checks that the connection still works: on the foreground, on a network change and by the probe.
extension WebSocketManager {
  /// Checks the connection when the app returns to the foreground. Returns at once.
  ///
  /// - No connection wanted (`disconnect()`, or no `connect()` yet): nothing.
  /// - No socket: a dial starts at once with the backoff reset, unless one is already packing.
  /// - A socket that is still opening or authenticating is left alone; the AUTH timeout covers it.
  /// - An authenticated socket is probed, unless a probe is in flight or the app was away for less
  ///   than `AppConstants.WebSocket.livenessProbeMinBackground`: the mediator logs each probe
  ///   against the user.
  ///
  /// - Parameter backgroundFor: how long the app was in the background, or nil when that is
  ///   unknown, as on the first foregrounding of the process. Nil probes.
  public func checkLiveness(backgroundFor: Duration? = nil) {
    stateLock.withLock { state in
      if state.intentionalDisconnect { return }

      // Whatever the absence: a reconnect waiting out its backoff dials anyway once that runs
      // out, up to 30 s from now, and the user is looking at the app now.
      if !isConnectedState.value {
        if state.socket == nil { dialNowLocked(&state, reason: "Foreground with no socket") }
        return
      }

      if let backgroundFor, backgroundFor < AppConstants.WebSocket.livenessProbeMinBackground {
        log.debug(
          "Foreground after \(backgroundFor.components.seconds) s away - no liveness probe")
        return
      }

      startProbeLocked(&state, reason: "Foreground liveness probe starting")
    }
  }

  /// A control request written on the connection `connectionID` got no answer within its time
  /// (`MediatorControlClient`): probes that connection as `checkLiveness(backgroundFor:)` does,
  /// with no gate on the time away, since the app is in the foreground and a request has just
  /// gone unanswered. A socket that has gone half open is then redialled after
  /// `AppConstants.WebSocket.livenessProbeTimeout`, and what waited for a connection, an
  /// attachment transfer, picks up the new one. Returns at once.
  ///
  /// Nothing happens in the background, when no connection is wanted, when `connectionID` is no
  /// longer the current authenticated connection, or while a probe is in flight.
  public func probeAfterControlTimeout(_ connectionID: Int) {
    stateLock.withLock { state in
      guard !state.intentionalDisconnect, state.connectionGeneration == connectionID,
        isConnectedState.value, isInForeground()
      else { return }
      startProbeLocked(&state, reason: "Control request unanswered - liveness probe starting")
    }
  }

  /// Caller holds `stateLock`, and the connection is authenticated. Probes its socket, unless a
  /// probe is in flight.
  private func startProbeLocked(_ state: inout State, reason: String) {
    if state.isActive(state.livenessJob) { return }
    let generation = state.connectionGeneration
    let socket = state.socket
    let framesReceived = state.socketFramesReceived
    log.debug(reason)
    state.livenessJob = launchJobLocked(&state) { manager, _ in
      await manager.probe(socket: socket, generation: generation, framesReceived: framesReceived)
    }
  }

  /// Reports the device's default network by its handle, or nil once it is lost.
  ///
  /// Once `AppConstants.WebSocket.networkChangeRedialDebounce` passes with no further change:
  /// with no socket a dial starts at once; a socket dialled before any default network was known
  /// takes the new default as its own; a socket dialled on another default network is closed and
  /// redialled. The loss of the default network pauses the dial loop until the next one is
  /// reported, and cancels at once a socket dialled on the network lost.
  public func onDefaultNetworkChanged(_ handle: Int64?) {
    stateLock.withLock { state in
      let previousHandle = state.defaultNetworkHandle
      state.defaultNetworkHandle = handle
      state.defaultNetworkLost = handle == nil
      cancelLocked(&state, state.networkRedialJob)
      guard handle != nil else {
        state.networkRedialJob = nil
        // The block went with the network. The next default network reports its own status.
        state.defaultNetworkBlocked = false
        onDefaultNetworkLostLocked(&state, lostHandle: previousHandle)
        return
      }
      state.networkRedialJob = launchJobLocked(&state) { manager, jobID in
        do {
          try await manager.clock.sleep(for: AppConstants.WebSocket.networkChangeRedialDebounce)
        } catch {
          return
        }
        // A newer change can cancel this job after the sleep returned but before the lock was
        // free. That change owns the reaction now.
        manager.stateLock.withLock { state in
          guard state.activeJobs.contains(jobID) else { return }
          manager.onDefaultNetworkSettledLocked(&state)
        }
      }
    }
  }

  /// Acts on a default-network change once it has settled. A socket dialled before any default
  /// network was reported adopts the default reported now, the one it most likely runs on.
  private func onDefaultNetworkSettledLocked(_ state: inout State) {
    if state.intentionalDisconnect { return }
    let socketHandle = state.socketNetworkHandle
    let defaultHandle = state.defaultNetworkHandle
    if state.socket == nil {
      dialNowLocked(&state, reason: "Default network changed with no socket")
    } else if socketHandle == nil {
      state.socketNetworkHandle = defaultHandle
    } else if let defaultHandle, socketHandle != defaultHandle {
      forceReconnectLocked(
        &state, expectedGeneration: state.connectionGeneration, reason: "Default network changed",
        cancelSocket: false)
    }
  }

  /// The default network `lostHandle` is gone; nil when none was on record.
  ///
  /// A socket dialled on another network may still work, so it is left to the settled change of
  /// the next default network. A socket dialled on the lost network, or before any default network
  /// was known, can no longer carry a frame, so it is cancelled now: the connection counts as
  /// down, the waiters fail, and the dial this starts pauses at once, as there is no network.
  private func onDefaultNetworkLostLocked(_ state: inout State, lostHandle: Int64?) {
    if state.intentionalDisconnect || state.socket == nil { return }
    if let socketHandle = state.socketNetworkHandle, socketHandle != lostHandle {
      log.debug(
        "Default network lost - the socket runs on another network, left to the next default")
      return
    }
    forceReconnectLocked(
      &state, expectedGeneration: state.connectionGeneration, reason: "Default network lost",
      cancelSocket: true)
  }

  /// Reports whether the system blocks this app's traffic on the default network.
  ///
  /// While blocked, the dial loop pauses rather than failing attempt after attempt. A socket is
  /// left as it is. When the block lifts with no socket, a dial starts at once with the backoff
  /// reset.
  public func onDefaultNetworkBlockedChanged(_ blocked: Bool) {
    stateLock.withLock { state in
      if state.defaultNetworkBlocked == blocked { return }
      state.defaultNetworkBlocked = blocked
      if blocked {
        log.info("Network access blocked for this app - dialling pauses")
        return
      }
      if state.intentionalDisconnect || state.socket != nil { return }
      dialNowLocked(&state, reason: "Network access unblocked")
    }
  }

  /// Dials at once with the backoff reset, unless a dial is already under way: only one waiting
  /// out its backoff is cut short, and one that is preparing its AUTH is left to finish. The
  /// caller holds `stateLock`, and there is no socket.
  private func dialNowLocked(_ state: inout State, reason: String) {
    state.backoff.reset()
    if state.isActive(state.reconnectJob) && !state.dialWaitingInBackoff {
      log.debug("\(reason) - a dial is already under way")
      return
    }
    log.info("\(reason) - dialling now")
    startDialLocked(&state, initialDelay: .zero)
  }

  /// Why the dial loop may not attempt now, or nil when it may: in the background
  /// (`docs/protocols/push.md` decision A), and in the foreground while the system blocks this
  /// app's traffic or the default network was lost and no new one has been reported. The
  /// foreground is read here, at each attempt.
  func dialPauseLocked(_ state: State) -> String? {
    let foreground = isInForeground()
    if !foreground { return "App in the background - dial paused until it returns" }
    if state.defaultNetworkBlocked || state.defaultNetworkLost {
      return "No usable network - dial paused until one is reported"
    }
    return nil
  }

  /// Sends the liveness probe on `socket`, the authenticated socket of `generation`, and redials
  /// when the mediator does not answer it.
  ///
  /// - No ACK in time and no frame received on `socket` since the probe went out: the socket is
  ///   cancelled and redialled, unless the connection was replaced or dropped meanwhile.
  /// - No ACK in time, but a frame arrived after the probe: the mediator still serves the socket,
  ///   and its answer can still be waiting behind those frames. The socket is kept.
  /// - Anything that stops the probe before it is sent proves nothing: it is logged and the check
  ///   skipped.
  func probe(
    socket: (any WebSocketTransport)?, generation: Int, framesReceived: FrameCounter
  ) async {
    let probeID = newID()
    let packedProbe: String
    do {
      guard let packed = try await packEmptyAck(id: probeID, label: "Liveness probe") else {
        return
      }
      packedProbe = packed
    } catch is CancellationError {
      return
    } catch {
      log.warning(
        "Liveness probe failed (\(errorTypeName(error))) - check skipped")
      return
    }

    // Read after the pack and right before the send, which nothing in between suspends, so a
    // frame that arrived before the probe went out never counts as an answer to it.
    let framesBeforeProbe = framesReceived.value
    let result: AckResult
    do {
      result = try await sendAndAwaitAck(
        socket: socket, messageID: probeID, packedMessage: packedProbe,
        timeout: AppConstants.WebSocket.livenessProbeTimeout)
    } catch {
      return
    }
    switch result {
    case .timedOut:
      if framesReceived.value != framesBeforeProbe {
        log.info(
          "Liveness probe ACK not decoded in time, but the socket received frames after it - socket kept"
        )
      } else {
        Diag.event(.wsPingTimeout)
        stateLock.withLock { state in
          forceReconnectLocked(
            &state, expectedGeneration: generation, reason: "Liveness probe unanswered",
            cancelSocket: true)
        }
      }
    case .acked, .nacked, .unpaidAgain:
      // A NACK is an answer too, though the mediator ACKs an empty ACK
      log.debug("Liveness probe answered - socket kept")
    case .notConnected, .failed:
      log.debug("Liveness probe ended with the connection already down")
    }
  }

  /// Packs an ACK with no ids and message id `id`, from our mediator-facing DID to the mediator:
  /// the frame of the liveness probe, which the mediator always ACKs. It never opens Navia.
  ///
  /// - Parameter label: names the caller in the log lines.
  /// - Returns: the packed frame, or nil when there is none to send: no mediator-facing DID, no
  ///   connection wanted any more, or Navia closed.
  /// - Throws: what the pack throws otherwise.
  private func packEmptyAck(id: String, label: String) async throws -> String? {
    guard let did = try await mediatorDidRepository.getOwnMediatorDid() else {
      log.warning("\(label) skipped: no mediator-facing DID")
      return nil
    }
    if stateLock.withLock({ $0.intentionalDisconnect }) {
      log.debug("\(label) skipped: no connection wanted")
      return nil
    }
    let mediatorDID = endpoint.mediatorDID
    let plaintext = MediatorPlaintext.ack(id: id, from: did, ids: [], mediatorDID: mediatorDID)
    switch try await packer.packDirect(plaintext, from: did, to: mediatorDID, openNavia: false) {
    case .packed(let packed):
      return packed
    case .naviaClosed:
      log.debug("\(label) skipped: Navia is closed")
      return nil
    }
  }
}
