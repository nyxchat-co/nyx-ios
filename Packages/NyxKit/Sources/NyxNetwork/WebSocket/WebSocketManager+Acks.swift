import Foundation
import NyxDomain
import NyxFoundation
import NyxOnion
import NyxProtocol
import os

/// The ACKs the dispatch stage queues for the mediator.
extension WebSocketManager {
  /// Queues the ACK for `ackTarget`, a delivery that arrived on the connection of `generation`,
  /// for the ACK sender, so the dispatch stage moves straight on. Nothing is sent once
  /// `disconnect()` has ended that connection. `receivedAt` is when the mediator received a
  /// delivery that is stored (`QueueProgress.settledUntil`).
  func launchAck(
    _ ackTarget: String, generation: Int, origin: (any InboundOrigin)? = nil,
    receivedAt: Int64? = nil
  ) {
    if let origin {
      // A whistle link's delivery is ACKed on that link's socket, which drops it itself once the
      // link has ended
      if origin.isRetired() {
        inboundLog.debug("ACK dropped: its whistle link ended")
      } else {
        origin.ack(target: ackTarget)
      }
      return
    }
    if isRetired(generation) {
      inboundLog.debug("ACK dropped: its connection was closed by disconnect")
      return
    }
    countQueueStep(generation: generation, settled: receivedAt)
    enqueue(PendingAck(target: ackTarget, generation: generation), on: pendingAcks)
  }

  /// Sends the ACK for a delivery that arrived on the connection of `generation`.
  ///
  /// Nothing is packed or sent once `disconnect()` has ended that connection, and the ACK is packed
  /// on an open Navia only: one that finds Navia closed is dropped, and the mediator redelivers.
  /// The gate is the raw socket, not the authenticated flag: the mediator registers our DID while
  /// handling the AUTH, so a delivery can land before we see the AUTH ACK. Failures are logged by
  /// type.
  ///
  /// - Parameter target: the mediator's `delivery_id` when it supplied one, otherwise the inner
  ///   DIDComm message id: the value the mediator matches against its delivery map.
  func sendAckMessage(target: String, generation: Int) async {
    if isRetired(generation) {
      inboundLog.debug("ACK dropped: its connection was closed by disconnect")
      return
    }
    let mediatorDID = endpoint.mediatorDID
    do {
      guard let serverDID = try await mediatorDidRepository.getOwnMediatorDid() else {
        inboundLog.error("No server DID found, cannot send ACK")
        return
      }
      let plaintext = MediatorPlaintext.ack(
        id: newID(), from: serverDID, ids: [target], mediatorDID: mediatorDID)
      let packed: String
      switch try await packer.packDirect(
        plaintext, from: serverDID, to: mediatorDID, openNavia: false)
      {
      case .packed(let frame):
        packed = frame
      case .naviaClosed:
        inboundLog.debug("ACK dropped: Navia closed - the mediator redelivers")
        return
      }

      // The pack suspends, and a disconnect() meanwhile ends this delivery's connection.
      if isRetired(generation) {
        inboundLog.debug("ACK dropped: its connection was closed by disconnect")
        return
      }
      guard isSocketOpenState.value else {
        inboundLog.error("WebSocket not open, cannot send ACK")
        return
      }
      let socket = stateLock.withLock { $0.socket }
      let sent =
        try socket.map { socket throws(FrameTooLargeError) in
          try writeFrame(socket, packed)
        } ?? false
      if sent {
        inboundLog.info("ACK SENT for a delivery")
      } else {
        inboundLog.error("Socket refused an ACK")
      }
    } catch is CancellationError {
      return
    } catch is FrameTooLargeError {
      // Reported by the budget check. The mediator redelivers the unACKed delivery.
    } catch {
      inboundLog.error("Failed to send ACK (\(errorTypeName(error)))")
    }
  }
}
