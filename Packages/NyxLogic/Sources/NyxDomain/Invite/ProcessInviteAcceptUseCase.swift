import NyxFoundation
import NyxProtocol

/// The scanner's side of pairing: nyx-android's `ProcessInviteAcceptUseCase`. Turns the PENDING
/// DIRECT conversation it created for a scanned QR code ACTIVE when the inviter's INVITE-ACCEPT
/// arrives.
///
/// An accept is bound to exactly one PENDING row by two DIDs:
///  - `from` is the QR code's DID, the inviter's pairwise DID. Navia's sender proof binds it to the
///    frame: Navia unpacks an accept only when its sender is proven, so one that is not never
///    reaches here and touches no conversation or contact.
///  - `to[0]` is our own pairwise DID on that row. Scanning the same QR code twice leaves one
///    PENDING row per scan, all with the same peer and each with its own DID of ours, and the
///    inviter answers only the INVITE it accepted. The row whose own DID is `to[0]` is that one.
///
/// The row goes ACTIVE once (a compare-and-set from PENDING), and only then is the peer written to
/// Contacts. When the accept says `shown` and the row's code was read with the camera, the same
/// write verifies the chat, and it takes the chat's pair secret from the accept's `pair`
/// (`ContactVerificationRepository.activateScan(conversationId:shown:pair:)`). The other PENDING rows for the same peer are removed: the inviter answers one scan per
/// code (it refuses every other scan once an accept is recorded, and burns the nonce when the accept
/// commits), so they can never go live, and left in place they would keep their DIDs advertised to
/// the mediator until the wait for an accept ends. A message is filed by its `from` alone, so one
/// of the peer's messages that arrived before this accept may sit in such a row; it moves to the
/// row that went live rather than being deleted with the other. Each row is removed only if it is still PENDING when
/// the delete runs, so an accept can never remove a row that is ACTIVE.
///
/// Known limitation: the `delivered` receipt for such a message is not recovered. The receipt goes
/// out when the message is stored, from our DID on the row it was filed in
/// (`MessageRepository.sendDeliveredReceipt`). That row can be a sibling the accept is not
/// addressed to when the QR code was scanned twice and the peer's message arrived ahead of its
/// accept. The receipt then comes from a DID the inviter never paired with, so the inviter matches
/// it to no conversation and never applies it, and the peer keeps a single tick on that message.
/// The message itself is kept: the fold moves it to the row that went live. Nothing re-sends the
/// receipt from the live row's DID.
///
/// A word code's accept also carries `known`, the owner's recognition tags. When one is the tag of a
/// chat of this device, the new chat is the same person as that one: the new chat is folded into the
/// old one and the old one's peer is told (`ContactVerificationRepository.mergeChats`), with no
/// question asked. A QR or link accept carries none, since the code's owner published its tags
/// before the scan.
///
/// The handler applies an accept before the next inbound frame is dispatched, so the peer's first
/// messages, which follow the accept, already find the leftover rows gone.
///
/// `body.nonce` is required, because it is part of the frame's wire format, but it is not compared
/// with the nonce in the QR code: the inviter echoes it back, and the sender proof on `from`
/// already binds the accept to the QR code's DID. Late delivery is accepted, with no age check,
/// because a genuine accept can sit in the mediator's queue indefinitely and refusing it would
/// leave the inviter's side ACTIVE and this side PENDING.
///
/// Only a top-level INVITE-ACCEPT is read. No genuine frame reaches the handler as a forward: Navia
/// wraps every peer message in a `routing/2.0/forward` addressed to the mediator, and the mediator
/// unwraps it before it delivers. A forward that does reach the handler was built to be read here,
/// and its attachment is plaintext the outer frame's sender proof says nothing about; such a frame
/// is not an INVITE-ACCEPT.
public struct ProcessInviteAcceptUseCase: Sendable {
  /// What one message turned out to be.
  public enum Result: Sendable, Hashable {
    case success(conversationId: String, senderName: String)
    case error(message: String)
    case notInviteAccept
  }

  static let unknownSender = "Unknown"

  private let messageRepository: any MessageRepository
  private let contactRepository: any ContactRepository
  private let contactVerification: any ContactVerificationRepository
  private let defaultTimer: ApplyDefaultChatTimerUseCase?
  private let owePeerProfile: OwePeerProfileUseCase?
  private let newContactRings: (any NewContactRings)?
  private let log: NyxLog

  /// `defaultTimer` gives the chat the lifetime chosen for new chats once it is active; nil leaves
  /// it without. `owePeerProfile` owes our name to the peer then; nil sends none.
  public init(
    messageRepository: any MessageRepository,
    contactRepository: any ContactRepository,
    contactVerification: any ContactVerificationRepository,
    defaultTimer: ApplyDefaultChatTimerUseCase? = nil,
    owePeerProfile: OwePeerProfileUseCase? = nil,
    newContactRings: (any NewContactRings)? = nil
  ) {
    self.init(
      messageRepository: messageRepository,
      contactRepository: contactRepository,
      contactVerification: contactVerification,
      defaultTimer: defaultTimer,
      owePeerProfile: owePeerProfile,
      newContactRings: newContactRings,
      log: NyxLog(.contacts))
  }

  init(
    messageRepository: any MessageRepository,
    contactRepository: any ContactRepository,
    contactVerification: any ContactVerificationRepository,
    defaultTimer: ApplyDefaultChatTimerUseCase? = nil,
    owePeerProfile: OwePeerProfileUseCase? = nil,
    newContactRings: (any NewContactRings)? = nil,
    log: NyxLog
  ) {
    self.messageRepository = messageRepository
    self.contactRepository = contactRepository
    self.contactVerification = contactVerification
    self.defaultTimer = defaultTimer
    self.owePeerProfile = owePeerProfile
    self.newContactRings = newContactRings
    self.log = log
  }

  /// Processes an incoming DIDComm message and applies it when it is an INVITE-ACCEPT.
  ///
  /// - Returns: `.notInviteAccept` for any other type, and `.error` for an INVITE-ACCEPT that
  ///   cannot be applied.
  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ didCommMessage: String) async throws -> Result {
    do {
      log.debug("[SENDER] Parsing message for INVITE-ACCEPT")
      let messageJson = try JSONObject(parsing: didCommMessage)

      let messageType = messageJson.optString("type", fallback: "")
      log.debug("[SENDER] Type: '\(messageType)'")

      guard messageType.isSameText(as: DIDCommType.inviteAccept.rawValue) else {
        return .notInviteAccept
      }
      log.info("[SENDER] INVITE-ACCEPT message")

      return try await parseInviteAccept(messageJson)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch let error as JSONError {
      // Only a frame that cannot be read is a result. A failure of a conversation lookup or write
      // propagates, so the inbound journal keeps the frame instead of ACKing an accept that never
      // activated its conversation.
      log.error("[SENDER] Parse error: \(errorTypeName(error))")
      // By type only: the parse error can quote the frame it could not read, and the handler logs
      // this result
      return .error(message: "Failed to parse INVITE-ACCEPT: \(errorTypeName(error))")
    }
  }

  /// Parses the INVITE-ACCEPT fields and updates the conversation's status.
  private func parseInviteAccept(_ acceptJson: JSONObject) async throws -> Result {
    log.info("[SENDER] Parsing INVITE-ACCEPT fields")

    guard let body = acceptJson.optJSONObject("body") else {
      return .error(message: "Missing message body")
    }

    // Required by the wire format, never compared: the inviter echoes the QR code's nonce, and the
    // sender proof on `from` already binds this accept to the QR code's DID.
    let nonce = body.optString("nonce", fallback: "")

    // "ime" is the peer's display name: attacker-controlled text on its way into local storage
    // and the contact list, so it is bounded here rather than trusted.
    let boundedName = AndroidText.prefix(
      body.optString("ime", fallback: ""), utf16Units: AppConstants.Invite.maxQRNameLength)
    let senderName = boundedName.isBlank ? Self.unknownSender : boundedName
    let from = acceptJson.optString("from", fallback: "")
    // Our own pairwise DID on the row this accept answers.
    let myDid = acceptJson.optJSONArray("to")?.optString(0, fallback: "") ?? ""

    log.debug("[SENDER] Nonce: \(LogRedaction.redact(nonce))")
    log.debug("[SENDER] From DID: \(LogRedaction.redact(from))")

    if nonce.isBlank || from.isBlank || myDid.isBlank {
      return .error(message: "Missing required fields")
    }

    log.info("[SENDER] Searching for the pending conversation")

    let candidates = try await messageRepository.findPendingDirectConversations(peerDid: from)
    let match = candidates.first { candidate in
      candidate.participants.first { $0.isCurrentUser }?.userId.isSameText(as: myDid) == true
    }
    guard let conversation = match else {
      // Fixed text: both DIDs came in on this frame, and neither belongs in a log.
      log.warning("[SENDER] No PENDING conversation matches this INVITE-ACCEPT")
      let active = try await repairContactOfActiveRow(
        from: from, myDid: myDid, senderName: senderName)
      if let active,
        let kept = try await finishReplay(active.id, body: body, from: from, nonce: nonce)
      {
        return .success(conversationId: kept, senderName: senderName)
      }
      return .error(message: "No pending conversation for this invite")
    }

    // ACTIVE with optimistic locking, only while it is still PENDING, so a duplicate
    // INVITE-ACCEPT cannot apply twice. The accept's `shown` says the code never left its screen:
    // a claim of the proven sender, which verifies the contact only on a row whose code this
    // device read with its camera. The activation is one write, so a crash never leaves the row
    // ACTIVE and unverified.
    log.info("[SENDER] Updating the conversation to ACTIVE with an optimistic lock")
    let updateSuccess = try await contactVerification.activateScan(
      conversationId: conversation.id, shown: InviteVerificationBody.parseShown(.object(body)),
      pair: InviteVerificationBody.parsePair(.object(body)))

    guard updateSuccess else {
      log.warning(
        "[SENDER] Conversation was not PENDING or already processed (race condition avoided)")
      let active = try await repairContactOfActiveRow(
        from: from, myDid: myDid, senderName: senderName)
      if let active,
        let kept = try await finishReplay(active.id, body: body, from: from, nonce: nonce)
      {
        return .success(conversationId: kept, senderName: senderName)
      }
      return .error(message: "Conversation was already activated or not in PENDING state")
    }

    log.info("[SENDER] Conversation updated to ACTIVE")

    // The timer's line would reach a linked device ahead of the chat, which drops it, so it is set
    // behind the announcement; before a merge where one may fold this chat away
    let mayMerge = InviteVerificationBody.parseKnown(.object(body)) != nil
    if mayMerge { await defaultTimer?(conversationId: conversation.id) }

    try await removeSiblingPendingConversations(
      candidates.filter { !$0.id.isSameText(as: conversation.id) },
      activatedConversationId: conversation.id)

    var kept = conversation.id
    do {
      try await storeContact(conversation, from: from, senderName: senderName)
      log.info("[SENDER] INVITE-ACCEPT processed")
      if let merged = try await mergeIntoKnownChat(
        conversation.id, body: body, from: from, nonce: nonce)
      {
        kept = merged
      }
    } catch {
      await announce(kept, applyingTimer: !mayMerge)
      throw error
    }
    await announce(kept, applyingTimer: !mayMerge)
    return .success(conversationId: kept, senderName: senderName)
  }

  /// A replay of an accept whose row is active already: the run before may have died ahead of its
  /// merge or of the announcement. Told twice, a linked device changes nothing.
  ///
  /// - Returns: the chat that stays, when the merge was made now.
  private func finishReplay(
    _ conversationId: String, body: JSONObject, from: String, nonce: String
  ) async throws -> String? {
    let kept = try await mergeIntoKnownChat(conversationId, body: body, from: from, nonce: nonce)
    await newContactRings?.contactActive(conversationId: kept ?? conversationId)
    return kept
  }

  /// Behind the contact and the merge, so that the chat goes out with its contact and is not one
  /// that was folded. Owed after a failure too: the accept that runs again finds the chat active
  /// and owes nothing.
  private func announce(_ conversationId: String, applyingTimer: Bool) async {
    await newContactRings?.contactActive(conversationId: conversationId)
    if applyingTimer { await defaultTimer?(conversationId: conversationId) }
    await owePeerProfile?(conversationId, handshake: true)
  }

  /// Folds `conversationId` into the chat of this device that the accept's `known` tags name.
  ///
  /// - Returns: the chat that stays, or nil when the accept named none or the merge was not done.
  private func mergeIntoKnownChat(
    _ conversationId: String, body: JSONObject, from: String, nonce: String
  ) async throws -> String? {
    guard let known = InviteVerificationBody.parseKnown(.object(body)),
      let chat = try await contactVerification.recognise(
        known: known, codeDid: from, nonce: nonce, excluding: conversationId,
        includingBlocked: false),
      try await contactVerification.mergeChats(
        keeping: chat.conversationId, folding: conversationId)
    else { return nil }
    log.info("[SENDER] The new chat is a contact's - folded into the old one")
    return chat.conversationId
  }

  /// The connection is live, so the peer belongs in Contacts. The name the user typed for them
  /// when scanning beats the one the peer sent about itself; the peer's own name is only a
  /// fallback for a conversation that never captured one.
  ///
  /// Best-effort: the conversation is already ACTIVE and the chat works without a contact row, so
  /// a storage failure here must not report the acceptance as failed.
  private func storeContact(_ conversation: Conversation, from: String, senderName: String)
    async throws
  {
    let typedName = conversation.participants.first { !$0.isCurrentUser }?.displayName
    let knownName = typedName.flatMap { $0.isBlank ? nil : $0 } ?? senderName
    do {
      try await contactRepository.upsertDirectContact(
        conversationId: conversation.id, peerDid: from, displayName: knownName)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("[SENDER] Could not store the new contact: \(errorTypeName(error))")
    }
  }

  /// A redelivered accept whose row is already ACTIVE: the process may have died after the row
  /// went ACTIVE and before its contact was stored, so the contact is written again (it is an
  /// upsert, so a stored one is only refreshed). Only a DIRECT ACTIVE row of this peer on our own
  /// DID counts. The accept itself is still refused.
  @discardableResult
  private func repairContactOfActiveRow(from: String, myDid: String, senderName: String)
    async throws -> Conversation?
  {
    do {
      guard
        let active = try await messageRepository.findConversationByParticipantDid(from),
        active.type == .direct, active.status == .active,
        active.participants.first(where: { $0.isCurrentUser })?.userId.isSameText(as: myDid)
          == true,
        active.participants.first(where: { !$0.isCurrentUser })?.userId.isSameText(as: from)
          == true
      else { return nil }
      try await storeContact(active, from: from, senderName: senderName)
      return active
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("[SENDER] Could not look for the active row: \(errorTypeName(error))")
      return nil
    }
  }

  /// Removes the other PENDING DIRECT rows for the peer whose accept just activated
  /// `activatedConversationId`, moving any message already filed in one of them to that row.
  ///
  /// Each is a second scan of the same QR code. The inviter answers one scan per code, so none of
  /// them can go live. The repository re-checks each row's status inside the delete, so a row that
  /// went ACTIVE since `siblings` was read is kept and not counted.
  ///
  /// Best effort, one row at a time. A row that cannot be removed stays PENDING and hidden. It
  /// catches none of the peer's later messages, because routing prefers the ACTIVE row
  /// (`MessageRepository.findConversationByParticipantDid`), but its DID stays advertised to the
  /// mediator until the PENDING TTL runs out.
  private func removeSiblingPendingConversations(
    _ siblings: [Conversation], activatedConversationId: String
  ) async throws {
    if siblings.isEmpty { return }

    var removed = 0
    for sibling in siblings {
      do {
        if try await messageRepository.removePendingDirectConversation(
          sibling.id, moveMessagesTo: activatedConversationId)
        {
          removed += 1
        }
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        // The type only: an error's description can carry identifiers.
        log.warning(
          "[SENDER] Could not remove a sibling PENDING conversation: \(errorTypeName(error))")
      }
    }
    log.info("[SENDER] Removed \(removed) of \(siblings.count) sibling PENDING conversation(s)")
  }
}
