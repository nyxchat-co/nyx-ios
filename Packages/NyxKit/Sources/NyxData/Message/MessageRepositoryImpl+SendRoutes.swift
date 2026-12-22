import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// The route of one message to a whistle, a peer or a group.
extension MessageRepositoryImpl {
  /// Whether an attempt of this process holds `messageId`.
  func isInFlight(_ messageId: String) -> Bool {
    inFlight.withLock { $0[CodeUnitKey(messageId)] != nil }
  }

  func isHeldOffline(_ messageId: String) -> Bool {
    heldOffline.withLock { $0[CodeUnitKey(messageId)] != nil }
  }

  /// Whether this phone is what keeps `messageId` from leaving: no connection, or an app the
  /// mediator refuses.
  func isHeldHere(_ messageId: String) -> Bool {
    isHeldOffline(messageId) || (isInFlight(messageId) && !webSocketRepository.isConnected)
      || webSocketRepository.updateRequired != nil
  }

  /// Runs `block` with `messageId` recorded as in flight for its whole duration, and hands it how
  /// many attempts hold the message, this one included.
  ///
  /// Callers put every write that moves the row into `sending` inside `block`, so the registration
  /// is in place before the row can ever look stale to `failStaleSendingMessages(olderThan:)`.
  func tracked<T>(
    _ messageId: String, _ block: (_ holders: Int) async throws -> T
  ) async throws -> T {
    let key = CodeUnitKey(messageId)
    let holders = inFlight.withLock { held in
      let count = held[key, default: 0] + 1
      held[key] = count
      return count
    }
    defer {
      inFlight.withLock { held in
        guard let count = held[key] else { return }
        held[key] = count > 1 ? count - 1 : nil
      }
    }
    return try await block(holders)
  }

  /// Routes a `sending` message down the 1:1 or the group path and settles it as `sent` or
  /// `failed`, or returns it `delivered` when a receipt reached the row first (see `settle`).
  ///
  /// Shared by the first send and by every resend, so a replayed message travels the exact same
  /// envelope and fan-out code as the original attempt.
  ///
  /// Each attempt runs in its conversation's send queue (`sendQueues`) from the socket wait to the
  /// settle. The settle happens before the queue moves on, so the next send in the conversation
  /// sees this row's final status when it checks for an older failed message (`readyForWire`).
  ///
  /// `payload` says what goes on the wire: the text in `content`, or the descriptor of the
  /// message's uploaded items.
  func dispatch(
    _ message: Message, payload: Payload = .text, toFailedRecipients: Bool = false
  ) async throws -> Message {
    // Read on arrival, before the queue: a send that arrives while the socket is down counts as
    // one that waited, even when the socket is back by the time its turn comes.
    let arrivedOffline = !webSocketRepository.isConnected
    var entered = false

    do {
      return try await sendQueues.run(CodeUnitKey(message.conversationId)) {
        entered = true
        do {
          return try await route(
            message, arrivedOffline: arrivedOffline, payload: payload,
            toFailedRecipients: toFailedRecipients)
        } catch is CancellationError {
          // The row is already SENDING and this task is going away, so nothing else will settle
          // it: a chat closed mid-send, or a reconnect cancelling the outbox sweep. Settled where
          // the cancellation does not reach, because a call that honours it would fail too, which
          // is exactly how a row gets stranded in SENDING in the first place.
          // A whistle's row is the exception: it is queued for the link, and a cancelled send (a
          // chat closed, a link that dropped under the wait for its answer) refused nothing.
          _ = try await uncancelled { try await self.markFailedUnlessQueuedForLink(message) }
          throw CancellationError()
        } catch {
          log.error("Exception during message send: \(errorTypeName(error))")
          noteResendOwed(message.id)
          return try await markFailed(message)
        }
      }
    } catch is CancellationError where !entered {
      // Cancelled while an earlier send in this conversation still held the queue, which this
      // attempt never took.
      _ = try await uncancelled { try await self.markFailedUnlessQueuedForLink(message) }
      throw CancellationError()
    }
  }

  /// Picks the path for `message` by its conversation's type and status, with the send queue
  /// already held (see `dispatch`).
  ///
  /// `toFailedRecipients` is a replay to the recipients whose copy failed
  /// (`resendToFailedRecipients(messageId:)`), in a group or in a direct chat whose peer has linked
  /// devices; elsewhere it sends nothing.
  private func route(
    _ message: Message, arrivedOffline: Bool, payload: Payload, toFailedRecipients: Bool
  ) async throws -> Message {
    guard
      let conversationEntity = try await conversationStore.getConversationById(
        message.conversationId)
    else {
      log.error("Conversation not found")
      return try await markFailed(message)
    }

    let conversation = ConversationMapper.toDomainModel(conversationEntity)
    if conversation.status == .closed {
      // A closed whistle keeps its history readable but takes no new messages
      // (`docs/protocols/whistles.md`, "Handshake messages"). The organisation's thread DID may
      // already be gone, so a send would be encrypted for a recipient that no longer routes. A
      // group we left is CLOSED too (`docs/protocols/groups.md`, "Leaving and removal"): its
      // current member rows, ours included, are gone, so there is no one to send to and no DID to
      // send from.
      log.warning("Refusing to send into a closed conversation")
      return try await markFailed(message)
    }
    if conversation.type == .whistle && conversation.status == .pending {
      // Until the accept rebinds the organisation participant to a per-thread DID, the only
      // recipient on file is the opener DID, and nothing but the open is packed to it
      // (`docs/protocols/whistles.md`, "Handshake messages"). The row stays queued as it is, first
      // message included, and `flushWhistleQueue(conversationId:)` sends it to the thread DID after
      // the accept.
      log.warning("Not sending into a whistle that is still pending")
      return message
    }
    switch conversation.type {
    case .group:
      return try await sendToGroup(
        message, arrivedOffline: arrivedOffline, payload: payload,
        toFailedRecipients: toFailedRecipients)
    case .whistle:
      if toFailedRecipients { return message }
      return try await sendToWhistle(message, conversation: conversation, payload: payload)
    case .direct:
      // A chat of the maximum anonymity mode sends on its own link, but a peer with linked
      // devices needs one copy per device, which the fan-out sends on that link
      if try await speaksOnOwnLink(conversation), try await !peerHasLinkedDevices(conversation) {
        if toFailedRecipients { return message }
        return try await sendToWhistle(message, conversation: conversation, payload: payload)
      }
      return try await sendToPeer(
        message, conversation: conversation, arrivedOffline: arrivedOffline, payload: payload,
        toFailedRecipients: toFailedRecipients)
    case .noteToSelf:
      // No recipient, and no DID of ours to send from: a note is never packed. It reaches here as a
      // row left `sending`, or as an attachment whose blobs are up: it goes to our other devices
      // through the sync outbox and nowhere else.
      await recordSent(message)
      return try await settle(message, to: .sent)
    }
  }

  /// Whether the peer of the direct chat `conversation` has linked devices.
  private func peerHasLinkedDevices(_ conversation: Conversation) async throws -> Bool {
    guard let peer = conversation.participants.first(where: { !$0.isCurrentUser }) else {
      return false
    }
    return try await !devices.linkedOf(peer.userId).isEmpty
  }

  /// Whether `did`, one of ours, has a link of its own. A closed Navia cannot tell, and reads as no.
  func carriesOnOwnLink(_ did: String) async throws -> Bool {
    do {
      return try await whistleWire.carries(did)
    } catch is NaviaClosedError {
      return false
    }
  }

  /// Whether `conversation` is spoken from a DID of ours that has a link of its own, a mailbox of
  /// the maximum anonymity mode: its frames go on that link and never on the main socket. A closed
  /// Navia cannot tell, and reads as no.
  func speaksOnOwnLink(_ conversation: Conversation) async throws -> Bool {
    guard let own = conversation.participants.first(where: \.isCurrentUser) else { return false }
    do {
      return try await whistleWire.carries(own.userId)
    } catch is NaviaClosedError {
      return false
    }
  }

  /// Sends a message of an accepted whistle, or of a mailbox chat, on the account's own link, never
  /// on the main socket
  /// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"). A send never
  /// waits for Tor: with the link not authenticated nothing is packed, the link is woken, and the
  /// row stays `sending`; the link sends the queue
  /// (`flushWhistleQueue(conversationId:includeFailed:)`) once it is up, so the order the user
  /// wrote is kept.
  ///
  /// An attachment message goes the same way once its items are uploaded: its blobs went by the
  /// whistle lane, over the account's link and Tor (`docs/protocols/attachments.md`), and only the
  /// descriptor is sent here. The packed frame is not backed up: a whistle's frame is private to
  /// its link.
  private func sendToWhistle(
    _ message: Message, conversation: Conversation, payload: Payload
  ) async throws -> Message {
    guard let own = conversation.participants.first(where: \.isCurrentUser),
      let peer = conversation.participants.first(where: { !$0.isCurrentUser })
    else {
      log.error("Participant information missing")
      return try await markFailed(message)
    }
    let envelope: String
    switch payload {
    case .text:
      envelope = try await chatEnvelope(message)
    case .attachments:
      guard
        let attachments = try await attachmentPayloadOf(
          message, recipientDids: [peer.userId], conversationType: conversation.type)
      else { return try await markFailed(message) }
      envelope = try await attachmentEnvelope(message, attachments)
    }
    // A build the mediator refuses forwards from sends nothing: the row stays `sending`
    if heldForUpdate() { return message }
    let answer: AckResult
    do {
      answer = try await whistleWire.send(
        whistleDid: own.userId, to: peer.userId, envelope: envelope, openNavia: true)
    } catch is CancellationError {
      throw CancellationError()
    } catch is RatchetNoSessionError {
      // No Olm session with the thread yet: the row stays `sending`, and the session's arrival
      // sends it
      log.warning("Message waits for an Olm session with its recipient")
      return try await leaveWaiting(message)
    } catch {
      log.error("Whistle send failed: \(errorTypeName(error))")
      noteResendOwed(message.id)
      return try await markFailed(message)
    }
    switch answer {
    case .acked:
      if conversation.type == .direct { followers()?.frameWent(to: peer.userId) }
      return try await settle(message, to: .sent)
    case .notConnected, .timedOut, .failed:
      // Nothing was written, or the answer did not come: the row stays queued for the link, which
      // sends it again once it is authenticated
      log.info("Message queued: the whistle link is not up")
      return message
    case .nacked(let code, _):
      if code == .updateRequired { return message }
      // Never told: see `sendToPeer`
      if code == .gone, conversation.type == .direct {
        return try await settle(message, to: .sent)
      }
      if code == .rateLimited { noteResendOwed(message.id) }
      return try await markFailed(message)
    }
  }

  /// Sends a 1:1 message over the pairwise channel the conversation already carries.
  private func sendToPeer(
    _ message: Message, conversation: Conversation, arrivedOffline: Bool, payload: Payload,
    toFailedRecipients: Bool
  ) async throws -> Message {
    guard let senderParticipant = conversation.participants.first(where: \.isCurrentUser),
      let recipientParticipant = conversation.participants.first(where: { !$0.isCurrentUser })
    else {
      log.error("Participant information missing")
      return try await markFailed(message)
    }

    // A peer with linked devices is sent the group way: one copy and one recipient row per device
    // (navia's `docs/protocol.md`, 2.7)
    if try await !devices.linkedOf(recipientParticipant.userId).isEmpty {
      return try await fanOut(
        message, ourDid: senderParticipant.userId, roots: [recipientParticipant.userId],
        conversationType: conversation.type, arrivedOffline: arrivedOffline, payload: payload,
        toFailedRecipients: toFailedRecipients)
    }
    if toFailedRecipients { return message }

    let envelope: String
    switch payload {
    case .text:
      envelope = try await chatEnvelope(message)
    case .attachments:
      guard
        let attachments = try await attachmentPayloadOf(
          message, recipientDids: [recipientParticipant.userId],
          conversationType: conversation.type)
      else { return try await markFailed(message) }
      envelope = try await attachmentEnvelope(message, attachments)
    }

    // Checked before packing, the way the group path does it: encryption we cannot send is
    // wasted work, and on a replayed backlog it is wasted once per queued message. A socket that
    // is re-authenticating gets a bounded wait (see `readyForWire`); one still down after it
    // holds a first send `sending` for the connection (`holdOrFail`) and leaves a replay `failed`.
    switch try await readyForWire(message, arrivedOffline: arrivedOffline) {
    case .ready: break
    case .behindFailed:
      noteResendOwed(message.id)
      return try await markFailed(message)
    case .notConnected: return try await holdOrFail(message)
    }

    // A build the mediator refuses forwards from sends nothing: the row stays `sending`, as it does
    // for a pending whistle, and goes out after the update
    if heldForUpdate() { return message }

    // The envelope is built explicitly rather than handing `packRouted` the raw text: it parses
    // whatever it is given as JSON when it can, so a user whose message happens to look like JSON
    // would otherwise control the DIDComm `type` and `id` of their own message. Pinning `id` also
    // stops the recipient from filing the message under a fresh random id that no longer matches
    // ours.
    let navia = navia
    let from = senderParticipant.userId
    let to = recipientParticipant.userId
    let pack: @Sendable () async throws -> RoutedFrame = {
      try await navia.packRouted(envelope, from: from, to: to)
    }
    let routed: RoutedFrame
    do {
      routed = try await pack()
    } catch is RatchetNoSessionError {
      // No Olm session with the peer yet: the row stays SENDING, the stale sweep leaves it alone,
      // and the session's arrival sends it (`flushAwaitingSession(ourDid:peerDid:)`)
      log.warning("Message waits for an Olm session with its recipient")
      return try await leaveWaiting(message)
    }

    // Backup is best-effort: a storage failure must not present as a send failure. A descriptor
    // is never backed up: its copy is encrypted to the recipient, so this device has no use for a
    // key-bearing copy in the Navia store (`docs/protocols/attachments.md`, "On the device" step
    // 4).
    if payload == .text { try await backUpPackedMessage(message.id, routed.frame) }

    do {
      // `sent` means the mediator queued the forward: its ACK of the forward's id, not a write to
      // the socket. A NACK is a refusal, never `sent`.
      let wire = try await sendConfirmed(
        copies: [Copy(key: to, frame: routed)],
        failureLog: "WebSocket send failed", repack: { _ in try? await pack() })
      if wire.held { return message }
      if wire.acked.isEmpty {
        if wire.needsSubscription {
          return park(message)
        }
        // The contact closed the account. The message reads as sent, as one to a contact who never
        // opens the app does: that they are gone is theirs to tell
        if wire.gone { return try await settle(message, to: .sent) }
        if wire.unconfirmed { noteResendOwed(message.id) }
        return try await markFailed(message)
      }
      paymentNotices?.cleared(conversationID: message.conversationId)
      followers()?.frameWent(to: to)
      return try await settle(message, to: .sent)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.error("WebSocket send failed: \(errorTypeName(error))")
      noteResendOwed(message.id)
      return try await markFailed(message)
    }
  }

  /// Fans a group message out to every other member, one packed copy per recipient.
  ///
  /// DIDComm is pairwise, so a group message is N separate encryptions from our group DID to each
  /// member's group DID; there is no group key. All copies carry the same message id so every
  /// member's device files the same message rather than N unrelated ones.
  ///
  /// Each recipient has a row in `message_recipients` (`docs/protocols/groups.md`, "Reliability"),
  /// written `SENDING` before the first copy leaves (`claimRecipients`). A copy the socket takes
  /// moves its row to `SENT`, and every row the attempt leaves in `SENDING` ends `FAILED`; each
  /// move is a compare-and-set, so a row a `delivered` receipt moved to `DELIVERED` meanwhile stays
  /// there.
  ///
  /// A partial delivery still counts as `sent`: the message is on its way to at least one member,
  /// and marking it `failed` would invite the user to resend it to everyone who already has it.
  /// Only a total failure is `failed`. The members who missed it are owed a replay: the outbox
  /// sends the message again to its `FAILED` recipients who are still members, with
  /// `toFailedRecipients` set, and the message's own status stays where it is.
  private func sendToGroup(
    _ message: Message, arrivedOffline: Bool, payload: Payload, toFailedRecipients: Bool
  ) async throws -> Message {
    guard
      let ourGroupDid = try await groupRepository.getOurGroupDid(groupId: message.conversationId)
    else {
      log.error("No group DID for this conversation - not a member")
      return try await markFailed(message)
    }

    let memberDids = try await membersWhenWritten(
      groupId: message.conversationId, writtenAt: message.timestamp)
    if memberDids.isEmpty {
      // A group whose invitees have not answered yet: the message waits `sending` and goes out
      // when one invited by then joins (`flushGroupQueue(groupId:)`)
      if try await groupRepository.hasPendingInvites(
        groupId: message.conversationId, writtenAt: message.timestamp)
      {
        log.warning("Group has no member yet; the message waits for the first to join")
        return try await leaveWaiting(message)
      }
      log.error("Group has no other members to deliver to")
      return try await markFailed(message)
    }
    return try await fanOut(
      message, ourDid: ourGroupDid, roots: memberDids, conversationType: .group,
      arrivedOffline: arrivedOffline, payload: payload, toFailedRecipients: toFailedRecipients)
  }

  /// The members of `groupId` a message written at `writtenAt` goes to: the current ones, less
  /// those who joined after it other than through an invite of ours that was out by then. A send
  /// that comes later, a held message, a replay or a Retry, never hands the history to somebody it
  /// was not written for.
  func membersWhenWritten(groupId: String, writtenAt: Int64) async throws -> [String] {
    let joinedLater = Set(
      try await groupRepository.getMembersJoinedAfter(groupId: groupId, writtenAt: writtenAt)
        .map(CodeUnitKey.init))
    return try await groupRepository.getOtherMemberDids(groupId: groupId).filter {
      !joinedLater.contains(CodeUnitKey($0))
    }
  }

  /// The fan-out of `sendToGroup`, for any set of peers: `roots` are the members of a group, or the
  /// one peer of a direct chat that has linked devices, and a copy goes to each root and to each of
  /// its linked devices, from `ourDid`. A device is a recipient like a member: its own row, its
  /// own session, its own `SENT`.
  private func fanOut(
    _ message: Message, ourDid ourGroupDid: String, roots: [String],
    conversationType: ConversationType, arrivedOffline: Bool, payload: Payload,
    toFailedRecipients: Bool
  ) async throws -> Message {
    // A group DID that is a mailbox sends on its own link: the main socket is not waited for
    let onLink = try await carriesOnOwnLink(ourGroupDid)

    // Before the first copy is packed: the same bounded wait as the 1:1 path.
    if !onLink {
      switch try await readyForWire(message, arrivedOffline: arrivedOffline) {
      case .ready: break
      case .behindFailed: return try await markFailed(message)
      case .notConnected: return try await holdOrFail(message)
      }
    }

    // As on the 1:1 path: nothing is sent while the mediator refuses this build
    if heldForUpdate() { return message }

    // Pin the message id so every recipient files this under the same id we do. An attachment
    // message goes to each member that can take its descriptor, and as the protocol fallback text
    // to every other one, under the same id; neither is backed up. The payload is built for every
    // current member, a replay to some of them included, so each one gets what a first send would
    // have given them.
    let targets = try await devices.fanOut(roots)
    let memberDids = targets.map(\.did)
    let envelopes: GroupEnvelopes
    switch payload {
    case .text:
      envelopes = .same(try await chatEnvelope(message))
    case .attachments:
      guard
        let attachments = try await attachmentPayloadOf(
          message, recipientDids: roots, conversationType: conversationType)
      else { return try await markFailed(message) }
      envelopes = .byMember(
        descriptor: try await attachmentEnvelope(message, attachments),
        fallback: try await chatEnvelope(message.with(content: attachments.fallbackText)),
        payload: attachments,
        rootOf: Dictionary(
          targets.map { (CodeUnitKey($0.did), $0.root) }, uniquingKeysWith: { first, _ in first }))
    }
    let backUp = payload == .text

    // The claim sits inside the do: a claimed row can commit and the task still see a
    // cancellation, and the clean-up after it fails every row the attempt left in SENDING
    var recipientDids: [String] = []
    let outcome: FanOut
    do {
      recipientDids = try await claimRecipients(
        message.id, memberDids: memberDids, onlyFailed: toFailedRecipients)
      outcome =
        onLink
        ? try await sendCopiesOnLink(
          message, envelopes: envelopes, ourGroupDid: ourGroupDid, recipientDids: recipientDids)
        : try await sendCopies(
          message, envelopes: envelopes, backUp: backUp, ourGroupDid: ourGroupDid,
          recipientDids: recipientDids)
    } catch {
      // A copy that an error or a cancellation cut short. Where the cancellation does not reach,
      // for the reason `dispatch` settles that way.
      try await failRecipientsLeftSending(message.id)
      throw error
    }
    let delivered = outcome.delivered
    // A copy that failed to pack, that the mediator refused or did not answer. A fan-out the
    // mediator held for an update leaves its rows as they are.
    if !outcome.held { try await failRecipientsLeftSending(message.id) }

    // The mediator refused this build: the message and the copies still owed stay `sending`
    if outcome.held { return try await getMessage(messageId: message.id) ?? message }

    if toFailedRecipients {
      if delivered < recipientDids.count {
        log.warning(
          "Group message replay reached \(delivered) of \(recipientDids.count) recipient(s)")
      }
      // The message reached somebody before this replay, so its status stays as it is; the other
      // devices are told once it has reached anyone, whichever attempt got there
      if delivered > 0 { await recordSent(message) }
      return try await getMessage(messageId: message.id) ?? message
    }

    // A recipient an earlier attempt reached counts as well as one this attempt reached
    let rows = try await messageStore.getRecipients(message.id)
    let reachedEarlier = rows.contains {
      KotlinText.equals($0.status, MessageRecipientStatus.sent.rawValue)
        || KotlinText.equals($0.status, MessageRecipientStatus.delivered.rawValue)
    }
    if delivered == 0 && !reachedEarlier {
      // Copies waiting for a session are not a failure: the message stays SENDING until they go
      if rows.contains(where: {
        KotlinText.equals($0.status, MessageRecipientStatus.awaitingSession.rawValue)
      }) {
        return try await leaveWaiting(message)
      }
      // Everyone it was for has closed their account: never told, as in `sendToPeer`
      if !rows.isEmpty,
        rows.allSatisfy({ KotlinText.equals($0.status, MessageRecipientStatus.gone.rawValue) })
      {
        return try await settle(message, to: .sent)
      }
      // A direct chat is parked like the 1:1 path parks it: it goes out when the contact writes
      if conversationType == .direct && outcome.needsSubscription { return park(message) }
      log.error("Group message reached none of \(recipientDids.count) recipient(s)")
      return try await markFailed(message)
    }

    if delivered < recipientDids.count {
      log.warning("Group message reached \(delivered) of \(recipientDids.count) recipient(s)")
    }

    // A member whose receipt reached a FAILED message already confirmed it, and the first member
    // to confirm is what turns a group message DELIVERED
    let confirmed = rows.contains {
      KotlinText.equals($0.status, MessageRecipientStatus.delivered.rawValue)
    }
    if conversationType == .direct {
      paymentNotices?.cleared(conversationID: message.conversationId)
    }
    return try await settle(message, to: confirmed ? .delivered : .sent)
  }

  /// Moves every recipient row of `messageId` this attempt left in `SENDING` to `FAILED`, where
  /// the calling task's cancellation does not reach.
  private func failRecipientsLeftSending(_ messageId: String) async throws {
    let messageStore = messageStore
    let clock = clock
    _ = try await uncancelled {
      try await messageStore.failSendingRecipients(
        messageId: messageId, now: clock.currentTimeMillis)
    }
  }

  /// Picks who this attempt sends `messageId` to among the current members `memberDids`, and moves
  /// each one's recipient row to `SENDING` before any copy leaves.
  ///
  /// A message with no rows yet, on its first attempt or sent before v11, goes to every member,
  /// each written a row in `SENDING`. A message that has rows goes only to its `FAILED` recipients
  /// who are members now, each claimed `FAILED → SENDING` by compare-and-set: a recipient who left
  /// keeps their `FAILED` row, a member who joined after the message has no row and is not sent
  /// it, and a row a receipt moved to `DELIVERED` first is not claimed. With `onlyFailed` (a replay
  /// of a message that reached somebody) a message without rows goes to nobody.
  ///
  /// - Returns: the recipients claimed, in member order.
  private func claimRecipients(_ messageId: String, memberDids: [String], onlyFailed: Bool)
    async throws -> [String]
  {
    let now = clock.currentTimeMillis
    let rows = try await messageStore.getRecipients(messageId)
    if rows.isEmpty && !onlyFailed {
      try await messageStore.insertRecipients(
        memberDids.map { recipientDid in
          MessageRecipientRecord(
            messageId: messageId, recipientDid: recipientDid,
            status: MessageRecipientStatus.sending.rawValue, updatedAt: now)
        })
      return memberDids
    }

    let failed = Set(
      rows.filter { KotlinText.equals($0.status, MessageRecipientStatus.failed.rawValue) }
        .map { CodeUnitKey($0.recipientDid) })
    var claimed: [String] = []
    for recipientDid in memberDids where failed.contains(CodeUnitKey(recipientDid)) {
      let moved = try await messageStore.transitionRecipientStatus(
        messageId: messageId, recipientDid: recipientDid, from: Self.recipientResendFrom,
        to: MessageRecipientStatus.sending.rawValue, now: now)
      if moved > 0 { claimed.append(recipientDid) }
    }
    return claimed
  }

  /// Moves `recipientDid`'s row of `messageId` `SENDING → SENT` once the socket took its copy.
  func recipientSent(_ messageId: String, recipientDid: String) async throws {
    _ = try await messageStore.transitionRecipientStatus(
      messageId: messageId, recipientDid: recipientDid, from: Self.recipientSettleFrom,
      to: MessageRecipientStatus.sent.rawValue, now: clock.currentTimeMillis)
  }

  /// Moves `recipientDid`'s row of `messageId` `SENDING → GONE` once the mediator answered `gone`:
  /// no replay claims it.
  func recipientGone(_ messageId: String, recipientDid: String) async throws {
    _ = try await messageStore.transitionRecipientStatus(
      messageId: messageId, recipientDid: recipientDid, from: Self.recipientSettleFrom,
      to: MessageRecipientStatus.gone.rawValue, now: clock.currentTimeMillis)
  }
}
