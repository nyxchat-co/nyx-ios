import NyxFoundation
import NyxProtocol

/// Processes the invitation messages that arrive on the WebSocket: nyx-android's
/// `ProcessIncomingInvitationUseCase`.
///
/// Parses DIDComm INVITE messages into `ConnectionInvitation`s.
///
/// Only a top-level INVITE is read. No genuine frame reaches the handler as a forward: Navia wraps
/// every peer message in a `routing/2.0/forward` addressed to the mediator, and the mediator unwraps
/// it before it delivers. A forward that does reach the handler was built to be read here, and its
/// attachment is plaintext the outer frame's sender proof says nothing about. Such a frame is not an
/// invitation and is dropped like any other type.
///
/// ## The sender comes first
/// `from` is the DID the new conversation is bound to and every later message is sent to. It is a
/// plaintext header, and Navia unpacks an INVITE only when its sender is proven, so one that is not
/// never reaches here: no pending-connection lookup, no prompt, no reply.
///
/// ## Why parsing is not enough
/// A pairwise DID is not a secret: it travels in a QR code and through the mediator. Showing the
/// accept prompt for any INVITE addressed to one of our DIDs would let anyone who learned a pairwise
/// DID summon that prompt at will. So a parsed INVITE is only surfaced when it can be matched back
/// to a pending connection *this device* created: same nonce, same pairwise DID, still inside its
/// TTL. Everything else is dropped without a prompt and without a reply.
///
/// An INVITE this device has already answered is not looked at again.
public struct ProcessIncomingInvitationUseCase: Sendable {
  /// What one message turned out to be.
  public enum Result: Sendable, Hashable {
    case success(ConnectionInvitation)
    case error(message: String)
    /// A syntactically valid INVITE that this device did not solicit. Handled silently: no
    /// prompt, no reply, nothing that would confirm the DID is live.
    case rejected(reason: InvitationRejectionReason)
  }

  /// The most code points of a request's note that are kept.
  static let maxNoteCodePoints = 140

  private let inviteRepository: any InviteRepository
  private let clock: any NyxClock
  private let log: NyxLog

  public init(inviteRepository: any InviteRepository) {
    self.init(inviteRepository: inviteRepository, clock: SystemClock(), log: NyxLog(.contacts))
  }

  init(inviteRepository: any InviteRepository, clock: any NyxClock, log: NyxLog) {
    self.inviteRepository = inviteRepository
    self.clock = clock
    self.log = log
  }

  /// Processes an incoming DIDComm message and extracts its invitation.
  ///
  /// - Returns: `.error` for anything that is not an INVITE; the handler logs it quietly and shows
  ///   nothing.
  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ didCommMessage: String) async throws -> Result {
    do {
      log.debug("[RECEIVER] Parsing message")
      let messageJson = try JSONObject(parsing: didCommMessage)

      let messageType = messageJson.optString("type", fallback: "")
      log.debug("[RECEIVER] Type: '\(messageType)'")

      guard messageType.isSameText(as: DIDCommType.invite.rawValue) else {
        return .error(message: "Not an invitation message - type was: '\(messageType)'")
      }
      log.info("[RECEIVER] INVITE message detected")

      switch try parseInvitation(messageJson) {
      case .success(let invitation):
        return try await validate(invitation, receivedAt: InboundReceivedAt.of(messageJson))
      case let parsed: return parsed
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch let error as JSONError {
      // Only a frame that cannot be read is a result. A failure of the pending-connection lookup
      // propagates, so the inbound journal keeps the frame instead of ACKing an INVITE that was
      // never judged.
      log.error("[RECEIVER] Parse error: \(errorTypeName(error))")
      // By type only: the parse error can quote the frame it could not read, and the handler logs
      // this result
      return .error(message: "Failed to parse invitation: \(errorTypeName(error))")
    }
  }

  /// Matches a parsed invitation against the pending connection this device created when it
  /// generated the QR code that carries `ConnectionInvitation.inviteId` as its nonce.
  ///
  /// This device may see the INVITE days after it was sent, so the code's lifetime is judged by
  /// `receivedAt`, when the mediator took the frame. The sender cannot set that time. A frame that
  /// carries none counts as sent now.
  private func validate(_ invitation: ConnectionInvitation, receivedAt: Int64?) async throws
    -> Result
  {
    guard let pending = try await inviteRepository.findPendingConnection(nonce: invitation.inviteId)
    else {
      log.warning("[RECEIVER] INVITE dropped - no pending connection for this nonce")
      return .rejected(reason: .unknownNonce)
    }

    if !pending.matchesInvitedDid(invitation.receiverDid) {
      log.warning(
        "[RECEIVER] INVITE dropped - addressed to \(LogRedaction.redact(invitation.receiverDid)), "
          + "expected \(LogRedaction.redact(pending.myPairwiseDid))")
      return .rejected(reason: .didMismatch)
    }

    let now = clock.currentTimeMillis
    if pending.isExpired(now: now) || (receivedAt ?? now) > pending.answeredUntil {
      log.warning("[RECEIVER] INVITE dropped - pending connection expired")
      return .rejected(reason: .expired)
    }

    if pending.isCode {
      // A word code is answered by its requester alone, and a declined or already requested code
      // shows nothing more. Each of these is silent, so nothing says a contact entered it.
      let refusal: InvitationRejectionReason? =
        if pending.declined {
          .codeDeclined
        } else if let requestedBy = pending.requestedBy, requestedBy != invitation.senderDid {
          .codeAnotherRequest
        } else {
          nil
        }
      if let refusal {
        log.warning("[RECEIVER] INVITE dropped - one-time code (\(refusal.rawValue))")
        return .rejected(reason: refusal)
      }
      if pending.isAcceptedForAnotherSender(invitation.senderDid) {
        return .rejected(reason: .anotherScanAccepted)
      }
      // The first requester wins: a second INVITE judged at the same time finds the first one
      // recorded, and is refused here
      guard
        try await inviteRepository.recordCodeRequest(
          nonce: invitation.inviteId, senderDid: invitation.senderDid, note: invitation.note)
      else {
        log.warning(
          "[RECEIVER] INVITE dropped - one-time code (\(InvitationRejectionReason.codeAnotherRequest.rawValue))"
        )
        return .rejected(reason: .codeAnotherRequest)
      }
      return .success(invitation)
    }

    if pending.isAcceptedForAnotherSender(invitation.senderDid) {
      // A second scan of the same QR code, arriving after the first one was answered. That accept
      // may be live on the scanner already, so this one is never offered.
      log.warning("[RECEIVER] INVITE dropped - this code was already answered for another scan")
      return .rejected(reason: .anotherScanAccepted)
    }

    log.info("[RECEIVER] INVITE matched a pending connection")
    var plain = invitation
    plain.note = nil
    return .success(plain)
  }

  /// Parses the invitation fields of `invitationJson`.
  ///
  /// - Throws: `JSONError` when the first element of `to` is absent, as Android's
  ///   `getString(0)` does.
  private func parseInvitation(_ invitationJson: JSONObject) throws(JSONError) -> Result {
    log.info("[RECEIVER] Parsing invitation fields")

    guard let body = invitationJson.optJSONObject("body") else {
      return .error(message: "Missing message body")
    }

    let nonce = body.optString("nonce", fallback: "")
    let from = invitationJson.optString("from", fallback: "")

    // "ime" is the sender's display name. It is attacker-controlled text that gets rendered in the
    // accept prompt, so it is made safe to show rather than trusted to be reasonable: no control,
    // format or separator characters, whitespace collapsed, at most 64 code points. Cleaning beats
    // rejecting: an odd name is a display problem, not an identity problem.
    let cleanedName = DisplayNameSanitizer.sanitize(body.optString("ime", fallback: ""))
    let senderName = cleanedName.isBlank ? "Unknown" : cleanedName

    // "to" holds my pairwise DID, the one the INVITE is addressed to.
    let myPairwiseDid: String
    if let toArray = invitationJson.optJSONArray("to"), !toArray.isEmpty {
      myPairwiseDid = try Self.string(at: 0, of: toArray)
    } else {
      myPairwiseDid = ""
    }

    log.debug("[RECEIVER] Nonce: \(LogRedaction.redact(nonce))")
    log.debug("[RECEIVER] From DID (sender): \(LogRedaction.redact(from))")
    log.debug("[RECEIVER] To DID (my pairwise): \(LogRedaction.redact(myPairwiseDid))")

    if nonce.isBlank || from.isBlank || myPairwiseDid.isBlank {
      return .error(message: "Missing required invitation fields (nonce, from, or to)")
    }

    return .success(
      ConnectionInvitation(
        inviteId: nonce,
        senderName: senderName,
        senderDid: from,
        receiverDid: myPairwiseDid,
        message: "Wants to connect with you",
        timestamp: clock.currentTimeMillis,
        // The note of a word-code request: bounded and cleaned like the name, and dropped again
        // for a QR code's pending
        note: {
          let note = DisplayNameSanitizer.sanitize(
            body.optString("note", fallback: ""), limit: Self.maxNoteCodePoints)
          return note.isBlank ? nil : note
        }()))
  }

  /// Android's `JSONArray.getString(index)`: the element as `optString` writes it, and an error
  /// where `optString` would fall back.
  private static func string(at index: Int, of array: JSONArray) throws(JSONError) -> String {
    guard let element = array.opt(index) else {
      throw JSONError("Value at \(index) is null.")
    }
    guard let text = AndroidText.optString(element) else {
      throw JSONError("Value at \(index) cannot be converted to String")
    }
    return text
  }
}
