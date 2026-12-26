import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// The scanner's side: the AUTH and invite messages it sends.
extension InviteRepositoryImpl {
  /// Scanner side: registers our freshly generated pairwise DID with the mediator and waits for
  /// the ACK.
  ///
  /// The wait is not optional. The INVITE that follows is addressed to the inviter's pairwise DID
  /// and routed by the mediator; if it arrives before the mediator has stored *our* pairwise DID,
  /// the reply path does not exist yet and the pairing silently fails.
  ///
  /// `MediatorAuthAdvertiser` owns the AUTH shape, the ACK correlation and the timeout; this
  /// method adapts its domain result to the `Result` the invite flow speaks. A cancelled caller
  /// gets the `CancellationError` as the failure, which `SendAuthMessageUseCase` throws on.
  public func sendAuthMessage(myDid: String, contactDid: String) async -> Result<
    String, any Error
  > {
    do {
      // Our DID on the PENDING DIRECT row the scan creates: class `connection`
      // (docs/protocols/push.md, "Advertise attributes and hints")
      switch try await mediatorAuthAdvertiser.advertise(myDid, request: .opening(.connection)) {
      case .success: return .success("AUTH message sent")
      case .error(let error): return .failure(error)
      case .loading: return .failure(KotlinException("Unexpected loading state"))
      }
    } catch {
      return .failure(error)
    }
  }

  /// Packs the INVITE from `myDid` to `contactDid` and writes it on the socket. A cancelled caller gets the
  /// `CancellationError` as the failure, which `SendInviteMessageUseCase` throws on.
  public func sendInviteMessage(
    myDid: String, contactDid: String, nonce: String, contactName: String, keys: InviteKeys,
    kem: Data? = nil, note: String? = nil
  ) async -> Result<String, any Error> {
    do {
      // The code holds the fingerprint of the inviter's ML-KEM key: the key is fetched and
      // checked before anything is sent. A missing or different key is a code that is no longer
      // valid, and no path starts a session without that check. A word code carried the key
      // itself, which is checked against the fingerprint here too.
      let bundle: PeerBundle
      if let kem {
        guard let checked = keys.bundle(with: kem) else {
          return .failure(InviteKeyUnavailableError(permanent: true))
        }
        bundle = checked
      } else {
        switch try await keyDirectory.fetch(did: contactDid, as: myDid) {
        case .failed(let permanent):
          return .failure(InviteKeyUnavailableError(permanent: permanent))
        case .ok(let fetched):
          guard let checked = keys.bundle(with: fetched) else {
            return .failure(InviteKeyUnavailableError(permanent: true))
          }
          bundle = checked
        }
      }
      // The INVITE is the first message of the Olm session: it is the pre-key message
      let started = await naviaRepository.startRatchetSession(
        ourDid: myDid, peerDid: contactDid, bundle: bundle)
      // A key the engine refuses is refused again: the code is no longer valid
      if case .error(.validationError) = started {
        return .failure(InviteKeyUnavailableError(permanent: true))
      }
      guard case .success = started else { return .failure(RatchetSessionNotStartedError()) }
      flowLog.info("SENDING INVITE MESSAGE")

      // The INVITE, with the nonce and the name; "ime" means "name" in Serbian
      var inviteMessage = JSONObject()
      inviteMessage.put("id", newID())
      inviteMessage.put("type", DIDCommType.invite.rawValue)
      inviteMessage.put("from", myDid)
      inviteMessage.put("to", JSONArray([contactDid]))
      var inviteBody = InviteBody(nonce: nonce, name: contactName).encoded()
      if let note, !KotlinText.isBlank(note) { inviteBody.put("note", note) }
      inviteMessage.put("body", inviteBody)
      let inviteText = Self.text(of: inviteMessage)

      if let sent = try await mailboxes?.send(
        inviteText, from: myDid, to: contactDid, openNavia: true)
      {
        return Self.result(of: sent, text: "INVITE message sent")
      }

      flowLog.info("PACKING MESSAGE...")
      let packResult = try await naviaRepository.packRouted(
        inviteText, senderDID: myDid, recipientDID: contactDid
      ).rethrowingCancellation()

      switch packResult {
      case .success(let routedFrame):
        flowLog.info("PACKED SUCCESSFULLY")
        flowLog.debug("\(routedFrame)")

        if !webSocketRepository.isConnected {
          flowLog.error("WebSocket not connected")
          return .failure(KotlinException("WebSocket not connected"))
        }

        // Send the packed message on the socket
        flowLog.info("SENDING TO WEBSOCKET...")
        do {
          try await webSocketRepository.sendPaid(routedFrame, with: payFunding)
          flowLog.info("INVITE SENT TO WEBSOCKET")
          return .success("INVITE message sent")
        } catch let unpaid as PaymentRequiredError {
          // Kept as its type: the caller opens the paywall for it
          flowLog.info("The INVITE needs a subscription")
          return .failure(unpaid)
        } catch let unconfirmed as SendUnconfirmedError {
          // Kept as its type: the caller must not undo what the inviter may already act on
          flowLog.warning("INVITE written, not confirmed (\(errorTypeName(unconfirmed)))")
          return .failure(unconfirmed)
        } catch let error where Self.isLostConnection(error) {
          flowLog.error("WebSocket disconnected during INVITE send (\(errorTypeName(error)))")
          return .failure(KotlinException("Connection lost. Please try again."))
        }
      case .error(let error):
        flowLog.error("PACK FAILED (\(errorTypeName(error)))")
        return .failure(KotlinException("Failed to pack INVITE message"))
      case .loading:
        return .failure(KotlinException("Unexpected loading state"))
      }
    } catch {
      if !(error is CancellationError) {
        flowLog.error("INVITE SEND ERROR (\(errorTypeName(error)))")
      }
      return .failure(error)
    }
  }

  public func fetchKnownTags(codeDid: String, nonce: String, via: String) async -> KnownTags? {
    let locator = KnownTagsBlob.locate(codeDid: codeDid, nonce: nonce)
    guard case .ok(let blob)? = try? await slotDirectory.get(id: locator.id, via: via) else {
      return nil
    }
    return KnownTagsBlob.open(blob, under: locator)
  }

  /// What a send on a mailbox's own socket came to, as the flow reads it.
  private static func result(of ack: AckResult, text: String) -> Result<String, any Error> {
    switch ack {
    case .acked: .success(text)
    // The mailbox's link paid already where it could
    case .nacked(.paymentRequired, _): .failure(PaymentRequiredError())
    case .nacked(let code, let retryAfterSeconds):
      .failure(MediatorNackedError(code: code, retryAfterSeconds: retryAfterSeconds))
    case .unpaidAgain: .failure(MediatorNackedError(code: .unavailable, retryAfterSeconds: nil))
    case .timedOut, .failed: .failure(SendUnconfirmedError(reason: "Frame was not confirmed"))
    case .notConnected: .failure(KotlinException("Connection lost. Please try again."))
    }
  }

  /// Whether `error`, from a send, is the socket refusing the frame for its state: Android's
  /// `IllegalStateException` from `WebSocketManager.sendMessage`. A frame refused for its size
  /// (`FrameTooLargeError`) is not: the connection stays up.
  private static func isLostConnection(_ error: any Error) -> Bool {
    error is WebSocketSendError
  }
}
