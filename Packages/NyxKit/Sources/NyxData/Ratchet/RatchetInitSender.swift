import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import os

/// Sends the bare `init` frames (`navia-ratchet/1.0/init`) that ask a peer for a new session.
///
/// The frame is the one peer frame that leaves without the ratchet: authcrypt from our DID proves
/// to the peer that the DID's key vouches for the identity key in the bundle. It is built by
/// `RatchetService.buildInit`, which stores the bundle's account and the send time before the frame
/// exists, packed on an open Navia only (a locked app never reopens the store for it) and sent
/// from its own task, so the inbound pipeline that asked for it never waits for the mediator.
///
/// A frame that cannot go out now (Navia closed, no socket) is not retried here: a `failed` is
/// asked for again by the next undecryptable frame, ten minutes on at the earliest, and a
/// `restored` by the restore's own pass. The first frame of an accepted `init` (`sendHello`) is
/// owed in the database and sent by the sweep of the next connect when this one fails.
public final class RatchetInitSender: RatchetInitSending, RatchetHelloSending, Sendable {
  private let service: @Sendable () -> RatchetService
  private let navia: NaviaManager
  private let webSocket: any WebSocketRepository
  private let whistleWire: any WhistleWire
  private let firstWriteHeld: @Sendable (_ ourDid: String) async -> Bool
  private let newID: @Sendable () -> String
  private let log = NyxLog(.navia)

  /// The sends running now, so a test can wait for them.
  private let sends = OSAllocatedUnfairLock<[UUID: Task<Void, Never>]>(initialState: [:])

  public init(
    service: @escaping @Sendable () -> RatchetService, navia: NaviaManager,
    webSocket: any WebSocketRepository, whistleWire: any WhistleWire,
    firstWriteHeld: @escaping @Sendable (String) async -> Bool,
    newID: @escaping @Sendable () -> String = WireLimits.newID
  ) {
    self.service = service
    self.navia = navia
    self.webSocket = webSocket
    self.whistleWire = whistleWire
    self.firstWriteHeld = firstWriteHeld
    self.newID = newID
  }

  public func send(ourDid: String, peerDid: String, reason: InitReason, haveUntil: Int64?) async {
    // Before it is built, so that neither a one-time key nor the pair's ten minutes go on an init
    // that does not leave
    if await firstWriteHeld(ourDid) { return }
    let envelope: String
    do {
      guard
        let built = try await service().buildInit(
          ourDid: ourDid, peerDid: peerDid, reason: reason, haveUntil: haveUntil)
      else { return }
      envelope = built
    } catch is CancellationError {
      return
    } catch {
      log.error("Could not build an init (\(errorTypeName(error)))")
      Diag.event(.ratchetInitFail, (.err, 0))
      return
    }
    let key = UUID()
    let task = Task { [service, navia, webSocket, whistleWire, log] in
      do {
        // A whistle account's frame goes on its own link, never on the main socket
        if try await whistleWire.carries(ourDid) {
          _ = try await whistleWire.sendUnconfirmed(
            whistleDid: ourDid, to: peerDid, envelope: envelope, openNavia: false)
          _ = self.sends.withLock { $0.removeValue(forKey: key) }
          return
        }
        let frame = try await navia.packRoutedIfOpen(envelope, from: ourDid, to: peerDid)
        try await webSocket.sendRouted(frame)
      } catch is CancellationError {
        // The connection or the session ended: nothing to report
      } catch {
        log.warning("An init was not sent (\(errorTypeName(error)))")
        Diag.event(.ratchetInitFail, (.err, 1))
        try? await service().initNotSent(ourDid: ourDid, peerDid: peerDid)
      }
      _ = self.sends.withLock { $0.removeValue(forKey: key) }
    }
    sends.withLock { $0[key] = task }
  }

  /// Sends `peerDid` the first frame of the session `ourDid` made from its `init`: an inner message
  /// of type `RatchetWire.typeHello` with no content, which leaves as a pre-key message and so
  /// gives the sender of the `init` its session. The caller waits for the mediator's ACK, on an
  /// open Navia only.
  ///
  /// - Returns: whether the mediator took the frame; false leaves it owed.
  /// - Throws: `CancellationError` when the caller is cancelled.
  public func sendHello(ourDid: String, peerDid: String) async throws -> Bool {
    do {
      var envelope = JSONObject()
      envelope.put("id", newID())
      envelope.put("type", RatchetWire.typeHello)
      envelope.put("body", "{}")
      let text = envelope.serialized() ?? "{}"
      if try await whistleWire.carries(ourDid) {
        let answer = try await whistleWire.send(
          whistleDid: ourDid, to: peerDid, envelope: text, openNavia: false)
        return answer == .acked
      }
      let frame = try await navia.packRoutedIfOpen(text, from: ourDid, to: peerDid)
      try await webSocket.sendRouted(frame)
      return true
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning("A first frame was not sent (\(errorTypeName(error)))")
      return false
    }
  }
}
