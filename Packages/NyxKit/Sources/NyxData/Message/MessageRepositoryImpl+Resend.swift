import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// A resend of history after which `unsent` messages were not acknowledged by the mediator.
struct ResendIncompleteError: Error { let unsent: Int }

/// Sending again what is waiting: failed messages, whistle queues and sessions that came up.
extension MessageRepositoryImpl {
  /// Replays a message that is already in the database, under its existing id.
  ///
  /// Only the status moves: the row keeps its id, content and timestamp, and the conversation
  /// timestamp is left alone so a replayed backlog does not reshuffle the chat list.
  ///
  /// The row re-enters `sending` by compare-and-set from `failed`, so this method alone keeps a
  /// `sent` or `delivered` message from going back on the wire: a row in any status other than
  /// `failed` comes back exactly as stored and nothing is sent. A group message that has recipient
  /// rows goes only to its `failed` recipients who are still members (see `sendToGroup`); a `sent`
  /// or `delivered` one with such recipients is `resendToFailedRecipients(messageId:)`' business.
  ///
  /// An attachment message resumes from its first incomplete step (`docs/protocols/attachments.md`,
  /// "On the device", "Resend"): with every item uploaded and fresh, its descriptor goes now, the
  /// way a text goes, and in a group under the same id; with an item still to prepare or upload, it
  /// comes back `sending`, handed to a transfer job. One whose blob is past its replay window is
  /// not claimed: its items are marked expired before sending, and a new message with a new id, new
  /// items, a new upload and a new key takes its place (`resendAsNew(_:)`); that new message is
  /// what this returns, and the old one is gone, so a second resend of it returns nil. A window
  /// that runs out between that check and the claim puts the message back to `failed`.
  ///
  /// A message in a `closed` conversation (a closed whistle, a group we left) comes back exactly as
  /// stored, before anything is claimed, prepared or uploaded: `route` would refuse it anyway, but
  /// only after an attachment's upload, or after a new message took the place of one past its
  /// replay window.
  ///
  /// A message of a whistle that is still pending comes back exactly as stored too: nothing but the
  /// open goes to the opener DID, and the queue leaves after the accept.
  public func resendMessage(messageId: String, byUser: Bool) async throws -> Message? {
    try await Self.$noRateLimitHold.withValue(true) {
      try await resend(messageId, claimFrom: Self.resendFrom, byUser: byUser)
    }
  }

  /// Sends the messages a whistle queued while it was pending, oldest first, now that its accept
  /// has bound the thread DID (`docs/protocols/whistles.md`, "Handshake messages"): the
  /// conversation's own messages in `sending` (stored with the first message, or typed since) or
  /// `failed` (swept by `failStaleSendingMessages(olderThan:)` while they waited), each one the way
  /// `resendMessage(messageId:)` sends it, so the first message goes out before anything typed
  /// afterwards.
  ///
  /// A row another attempt is already sending is skipped, and a conversation that is not an active
  /// whistle sends nothing.
  public func flushWhistleQueue(conversationId: String, includeFailed: Bool) async throws {
    let conversation = try await conversationStore.getConversationById(conversationId)
    guard let conversation,
      KotlinText.equals(conversation.type, ConversationType.whistle.rawValue),
      KotlinText.equals(conversation.status, ConversationStatus.active.rawValue)
    else {
      log.warning("Whistle queue not flushed: the conversation is not an active whistle")
      return
    }
    let owed = try await messageStore.getStaleSendingMessages(before: .max)
    let rows = includeFailed ? try await owed + messageStore.getFailedMessages() : owed
    var seen = Set<CodeUnitKey>()
    let queued = rows.enumerated()
      .filter {
        KotlinText.equals($0.element.conversationId, conversationId)
          && seen.insert(CodeUnitKey($0.element.id)).inserted
      }
      // Oldest first; equal timestamps keep their order, as Kotlin's `sortedBy` does
      .sorted { lhs, rhs in
        lhs.element.timestamp != rhs.element.timestamp
          ? lhs.element.timestamp < rhs.element.timestamp : lhs.offset < rhs.offset
      }
    // Runs in the inbound dispatch stage, so a rate-limited row ends FAILED for the outbox
    // instead of holding every inbound message behind it
    try await Self.$noRateLimitHold.withValue(true) {
      for row in queued {
        _ = try await resend(row.element.id, claimFrom: Self.flushFrom, skipIfHeld: true)
      }
    }
  }

  /// Never throws: it runs at the end of an accept, and a row it could not send stays `sending` for
  /// the next flush or the stale sweep.
  public func flushGroupQueue(groupId: String) async {
    do {
      let queued = try await messageStore.getStaleSendingMessages(before: .max)
        .filter { KotlinText.equals($0.conversationId, groupId) }
        .sorted { $0.timestamp < $1.timestamp }
      var seen = Set<CodeUnitKey>()
      // Runs in the inbound dispatch stage, so a rate-limited row ends FAILED for the outbox
      try await Self.$noRateLimitHold.withValue(true) {
        for row in queued where seen.insert(CodeUnitKey(row.id)).inserted {
          _ = try await resend(row.id, claimFrom: Self.flushFrom, skipIfHeld: true)
        }
      }
    } catch {
      log.warning("Group queue not flushed: \(errorTypeName(error))")
    }
  }

  public func flushAwaitingSession(ourDid: String, peerDid: String) async throws {
    // Runs in the session's arrival, so a rate-limited row ends FAILED for the outbox
    try await Self.$noRateLimitHold.withValue(true) {
      for conversation in try await directConversationsOf(ourDid: ourDid, peerDid: peerDid) {
        let queued = try await queuedMessages(
          conversationId: conversation.id, notSentBy: peerDid)
        for id in queued { _ = try await resend(id, claimFrom: Self.flushFrom, skipIfHeld: true) }
      }
      for row in try await messageStore.getAwaitingRecipientRows(recipientDid: peerDid) {
        guard let message = try await messageStore.getMessageById(row.messageId),
          try await copiesLeaveFrom(ourDid, in: message.conversationId)
        else { continue }
        let moved = try await messageStore.transitionRecipientStatus(
          messageId: row.messageId, recipientDid: peerDid, from: Self.recipientAwaitingFrom,
          to: MessageRecipientStatus.failed.rawValue, now: clock.currentTimeMillis)
        if moved == 0 { continue }
        if KotlinText.equals(message.status, MessageStatus.sending.rawValue) {
          _ = try await resend(message.id, claimFrom: Self.flushFrom, skipIfHeld: true)
        } else {
          _ = try await resendToFailedRecipients(messageId: message.id)
        }
      }
    }
  }

  public func resendUndelivered(ourDid: String, peerDid: String, haveUntil: Int64?) async throws {
    let now = clock.currentTimeMillis
    // Receipts are held behind the user's next frame, so a row the peer has stays SENT: with a
    // `haveUntil`, every row, SENT or delivered, is owed only when it left the device after what
    // the peer says it holds, within the window. Without one the peer holds nothing known, so a
    // SENT row is owed only when it left after the last message the peer is known to have taken:
    // sending the whole window again would be a storm. "Left" is by when the row left the device,
    // not when it was composed: a message composed before the peer's restore point but taken by
    // the mediator after it is not in the peer's backup
    let owedAfter = now - AppConstants.Ratchet.resendMaxAge.wholeMilliseconds
    let heldAfter = max(haveUntil ?? 0, owedAfter)
    let owedStatuses = [MessageStatus.sent.rawValue]
    let heldStatuses =
      haveUntil != nil
      ? [MessageStatus.delivered.rawValue, MessageStatus.read.rawValue] : []
    let pair = RatchetPair(ourDid: ourDid, peerDid: peerDid)
    let outcomes = OSAllocatedUnfairLock(initialState: [CodeUnitKey: ResendOutcome]())
    let takenBefore = resentRows.withLock { $0[pair] ?? [] }
    var unsent = 0
    try await Self.$noRateLimitHold.withValue(true) {
      try await Self.$writtenEarlier.withValue(true) {
        try await Self.$resendOutcomes.withValue(outcomes) {
          for conversation in try await directConversationsOf(ourDid: ourDid, peerDid: peerDid) {
            if KotlinText.equals(conversation.status, ConversationStatus.closed.rawValue) {
              continue
            }
            if try await isPendingWhistle(conversation.id) { continue }
            let leftAfter =
              if haveUntil != nil {
                heldAfter
              } else {
                try await messageStore.getLatestAcknowledgedAt(
                  conversationId: conversation.id, peerDid: peerDid) ?? -1
              }
            let rows = try await messageStore.getOwnMessagesSince(
              conversationId: conversation.id, peerDid: peerDid, statuses: owedStatuses,
              after: owedAfter,
              leftAfter: leftAfter,
              heldStatuses: heldStatuses, heldAfter: heldAfter,
              limit: AppConstants.Ratchet.maxResendPerPeer)
            for row in rows {
              // The mediator took it in an earlier pass of this debt
              if takenBefore.contains(CodeUnitKey(row.id)) { continue }
              let message = try MessageMapper.toDomainModel(row).with(status: .sending)
              // An attachment message sends its descriptor again, while every blob is still there
              // for the peer to fetch; one past that is the user's to resend as a new message
              let withItems = try await outgoingAttachments.hasItems(row.id)
              if withItems, !(try await outgoingAttachments.descriptorReplayable(row.id)) {
                continue
              }
              let payload: Payload = withItems ? .attachments : .text
              // Under the same id and without touching the row's status: the receiver drops a
              // duplicate
              _ = try await tracked(row.id) { holders in
                holders == 1 ? try await dispatch(message, payload: payload) : nil
              }
              switch outcomes.withLock({ $0[CodeUnitKey(row.id)] }) {
              case .acked: resentRows.withLock { $0[pair, default: []].insert(CodeUnitKey(row.id)) }
              // Refused for good: the row stays as the mediator's answer left it, and a message
              // the peer already took is never shown failed
              case .refused: break
              case .owed, nil: unsent += 1
              }
            }
          }
          let recipientHeldStatuses = heldStatuses.filter {
            !KotlinText.equals($0, MessageStatus.read.rawValue)
          }
          let recipientLeftAfter =
            if haveUntil != nil {
              heldAfter
            } else {
              try await messageStore.getLatestAcknowledgedAt(recipientDid: peerDid) ?? -1
            }
          let groupRows = try await messageStore.getRecipientRowsSince(
            recipientDid: peerDid, statuses: owedStatuses,
            after: owedAfter,
            leftAfter: recipientLeftAfter,
            heldStatuses: recipientHeldStatuses, heldAfter: heldAfter,
            limit: AppConstants.Ratchet.maxResendPerPeer)
          for row in groupRows {
            guard let message = try await messageStore.getMessageById(row.messageId),
              try await copiesLeaveFrom(ourDid, in: message.conversationId)
            else { continue }
            let moved = try await messageStore.transitionRecipientStatus(
              messageId: row.messageId, recipientDid: peerDid, from: [row.status],
              to: MessageRecipientStatus.failed.rawValue, now: now)
            if moved > 0 { _ = try await resendToFailedRecipients(messageId: row.messageId) }
          }
        }
      }
    }
    // The ratchet keeps the resend owed and serves it again on the next pass
    if unsent > 0 { throw ResendIncompleteError(unsent: unsent) }
    resentRows.withLock { _ = $0.removeValue(forKey: pair) }
  }

  public func pairsAwaitingSession() async throws -> [RatchetPair] {
    var pairs: [RatchetPair] = []
    var seen = Set<RatchetPair>()
    func add(_ pair: RatchetPair) {
      if seen.insert(pair).inserted { pairs.append(pair) }
    }
    for row in try await messageStore.getAllAwaitingRecipientRows() {
      guard let message = try await messageStore.getMessageById(row.messageId),
        let ourDid = try await copyOwnDid(of: message.conversationId)
      else { continue }
      add(RatchetPair(ourDid: ourDid, peerDid: row.recipientDid))
    }
    var byConversation: [CodeUnitKey: [MessageRecord]] = [:]
    var order: [String] = []
    for row in try await messageStore.getStaleSendingMessages(before: .max) {
      let key = CodeUnitKey(row.conversationId)
      if byConversation[key] == nil { order.append(row.conversationId) }
      byConversation[key, default: []].append(row)
    }
    for conversationId in order {
      guard let rows = byConversation[CodeUnitKey(conversationId)],
        let conversation = try await conversationStore.getConversationById(conversationId),
        !KotlinText.equals(conversation.type, ConversationType.group.rawValue)
      else { continue }
      let participants = ConversationMapper.toDomainModel(conversation).participants
      guard let own = participants.first(where: \.isCurrentUser)?.userId,
        let other = participants.first(where: { !$0.isCurrentUser })?.userId
      else { continue }
      if rows.contains(where: { !KotlinText.equals($0.senderId, other) }) {
        add(RatchetPair(ourDid: own, peerDid: other))
      }
    }
    return pairs
  }

  /// The ids of the messages of `conversationId` still in `sending` or `failed` that `peerDid` did
  /// not send, oldest first.
  private func queuedMessages(conversationId: String, notSentBy peerDid: String) async throws
    -> [String]
  {
    let rows =
      try await messageStore.getStaleSendingMessages(before: .max)
      + messageStore.getFailedMessages()
    var seen = Set<CodeUnitKey>()
    var queued: [(offset: Int, row: MessageRecord)] = []
    for (offset, row) in rows.enumerated() {
      guard KotlinText.equals(row.conversationId, conversationId),
        !KotlinText.equals(row.senderId, peerDid), seen.insert(CodeUnitKey(row.id)).inserted
      else { continue }
      queued.append((offset, row))
    }
    // Equal timestamps keep their order, as Kotlin's `sortedBy` does
    queued.sort { lhs, rhs in
      lhs.row.timestamp != rhs.row.timestamp
        ? lhs.row.timestamp < rhs.row.timestamp : lhs.offset < rhs.offset
    }
    return queued.map(\.row.id)
  }

  /// Whether the copies of the messages of `conversationId` leave from `ourDid`, or from the root
  /// it is a device DID of: our group DID in a group, our DID in a direct chat.
  private func copiesLeaveFrom(_ ourDid: String, in conversationId: String) async throws -> Bool {
    guard let own = try await copyOwnDid(of: conversationId) else { return false }
    return KotlinText.equals(own, try await devices.rootOf(ourDid))
  }

  /// The DID of ours the copies of a message of `conversationId` leave from.
  private func copyOwnDid(of conversationId: String) async throws -> String? {
    if let group = try await groupRepository.getOurGroupDid(groupId: conversationId) {
      return group
    }
    guard let entity = try await conversationStore.getConversationById(conversationId),
      !KotlinText.equals(entity.type, ConversationType.group.rawValue)
    else { return nil }
    return try await ourDidIn(ConversationMapper.toDomainModel(entity))
  }

  /// The direct and whistle conversations in which `ourDid` talks to `peerDid`.
  private func directConversationsOf(ourDid: String, peerDid: String) async throws
    -> [ConversationRecord]
  {
    let ourRoot = try await devices.rootOf(ourDid)
    return try await conversationStore.findAnyConversationCandidates(peerDid).filter { entity in
      if KotlinText.equals(entity.type, ConversationType.group.rawValue) { return false }
      let participants = ConversationMapper.toDomainModel(entity).participants
      return participants.contains { $0.isCurrentUser && KotlinText.equals($0.userId, ourRoot) }
        && participants.contains { !$0.isCurrentUser && KotlinText.equals($0.userId, peerDid) }
    }
  }

  /// Whether `entity` is a message of a group with nobody yet it was written for, and an invite
  /// that was out when it was written still unanswered: it waits for that invitee to join.
  func awaitsFirstMember(_ entity: MessageRecord) async throws -> Bool {
    guard let conversation = try await conversationStore.getConversationById(entity.conversationId),
      KotlinText.equals(conversation.type, ConversationType.group.rawValue),
      !KotlinText.equals(conversation.status, ConversationStatus.closed.rawValue)
    else { return false }
    let members = try await membersWhenWritten(
      groupId: entity.conversationId, writtenAt: entity.timestamp)
    if !members.isEmpty { return false }
    return try await groupRepository.hasPendingInvites(
      groupId: entity.conversationId, writtenAt: entity.timestamp)
  }

  /// Whether `entity` waits for an Olm session (navia's `docs/protocol.md`): a direct or
  /// whistle message whose pair has none, or a group message with a recipient row in
  /// `AWAITING_SESSION`. It waits however long that takes: a wait that ended in "Not sent" would
  /// tell that the other side has gone quiet.
  func awaitsSession(_ entity: MessageRecord) async throws -> Bool {
    guard let conversation = try await conversationStore.getConversationById(entity.conversationId)
    else { return false }
    // A chat that was closed takes nothing more: what still waited in it did not go
    if KotlinText.equals(conversation.status, ConversationStatus.closed.rawValue) { return false }
    if KotlinText.equals(conversation.type, ConversationType.group.rawValue) {
      return try await messageStore.countAwaitingRecipients(entity.id) > 0
    }
    let participants = ConversationMapper.toDomainModel(conversation).participants
    guard let own = participants.first(where: \.isCurrentUser)?.userId,
      let other = participants.first(where: { !$0.isCurrentUser })?.userId
    else { return false }
    // A linked device of the peer with no session yet keeps the message waiting beside the
    // sessions that exist
    if try await !devices.linkedOf(other).isEmpty,
      try await messageStore.countAwaitingRecipients(entity.id) > 0
    {
      return true
    }
    return try await navia.awaitsRatchetSession(from: own, to: other)
  }

  /// Whether `entity` waits for a contact that cannot know this linked device yet
  /// (`Introductions`): nothing has been asked of that contact, so it is this phone that holds the
  /// message.
  private func awaitsAnnouncing(_ entity: MessageRecord) async throws -> Bool {
    guard let told = introductions.withLock({ $0 })?(),
      let conversation = try await conversationStore.getConversationById(entity.conversationId),
      let ourRoot = try await copyOwnDid(of: entity.conversationId)
    else { return false }
    var waitsFor = try await messageStore.getRecipients(entity.id)
      .filter {
        KotlinText.equals($0.status, MessageRecipientStatus.awaitingSession.rawValue)
      }
      .map(\.recipientDid)
    if !KotlinText.equals(conversation.type, ConversationType.group.rawValue),
      let other = ConversationMapper.toDomainModel(conversation).participants
        .first(where: { !$0.isCurrentUser })?.userId,
      try await navia.awaitsRatchetSession(from: ourRoot, to: other)
    {
      waitsFor.append(other)
    }
    for did in waitsFor {
      if try await !told.knownFrom(ourRoot: ourRoot, peerDid: did) { return true }
    }
    return false
  }

  public func waitsForPeer(_ messageId: String) async throws -> Bool {
    guard let entity = try await messageStore.getMessageById(messageId),
      KotlinText.equals(entity.status, MessageStatus.sending.rawValue)
    else { return false }
    if heldForUpdate() || (isHeldHere(messageId) && isParked(entity.conversationId)) { return true }
    if try await messageStore.countAwaitingRecipients(messageId) > 0 { return true }
    if try await awaitsSession(entity) { return true }
    return try await awaitsFirstMember(entity)
  }

  /// `message` as its sender sees it. One that waits only for the other side, for the keys of a
  /// session or for an invitee to join, reads `sent`: this phone has done its part, and a bubble
  /// that stayed dimmed would tell that the contact is not there. The row itself stays `sending`. A
  /// whistle says in its chat what it waits for, and so does a chat that waits for a payment token.
  func asShown(_ message: Message) async throws -> Message {
    if message.status != .sending || isHeldHere(message.id) || isParked(message.conversationId) {
      return message
    }
    if message.attachments.contains(where: { $0.transferState != .uploaded }) { return message }
    if try await isLiveWhistle(message.conversationId) { return message }
    let entity = MessageMapper.toEntity(message)
    if try await awaitsSession(entity), !(try await awaitsAnnouncing(entity)) {
      return message.with(status: .sent)
    }
    return try await awaitsFirstMember(entity) ? message.with(status: .sent) : message
  }

  /// `message`, left `sending` for the other side, with its row written again so that an open chat
  /// reads it anew (`asShown(_:)`). A lifetime starts at this send, not when the message finally
  /// goes out: past its time the row is hidden and kept until it has gone out, then the sweep
  /// deletes it.
  func leaveWaiting(_ message: Message) async throws -> Message {
    _ = try await messageStore.transitionStatus(
      messageId: message.id, from: Self.settleFrom, to: MessageStatus.sending.rawValue)
    try await messageStore.startClockWhileWaiting(messageId: message.id)
    return try await getMessage(messageId: message.id) ?? message
  }

  /// Whether the row of `message` is gone: the sweep deletes a message that waited 30 days to go
  /// out. Only a message with a clock can be one the sweep took, so no other is looked up.
  func isGone(_ message: Message) async throws -> Bool {
    guard message.expiresAt != nil else { return false }
    return try await messageStore.isGone(message.id)
  }

  /// Whether `conversationId` is a whistle whose accept has not bound its thread DID yet.
  func isPendingWhistle(_ conversationId: String) async throws -> Bool {
    guard let conversation = try await conversationStore.getConversationById(conversationId)
    else { return false }
    return KotlinText.equals(conversation.type, ConversationType.whistle.rawValue)
      && KotlinText.equals(conversation.status, ConversationStatus.pending.rawValue)
  }

  /// Whether `conversationId` is a whistle that is not closed: its messages wait for its link, not
  /// for the sweep.
  func isLiveWhistle(_ conversationId: String) async throws -> Bool {
    guard let conversation = try await conversationStore.getConversationById(conversationId)
    else { return false }
    return KotlinText.equals(conversation.type, ConversationType.whistle.rawValue)
      && !KotlinText.equals(conversation.status, ConversationStatus.closed.rawValue)
  }

  /// `skipIfHeld` leaves a row another attempt is working on to that attempt, the way
  /// `dispatchUploaded(_:)` does: the check runs inside `tracked`, where registering and counting
  /// holders is one step, so a flush and an outbox claim of the same row send it once.
  /// `release` runs once the resend has taken the row over: its claim moved the row, or the
  /// conversation refuses the send and the row stays as it is.
  ///
  /// Every send but the user's Retry (`byUser`) carries the time the message was written
  /// (`writtenEarlier`), and its attachments take their turn where the chat's account is held
  /// (`SendsInTurn`).
  func resend(
    _ messageId: String, claimFrom: [String], skipIfHeld: Bool = false, byUser: Bool = false,
    release: (() -> Void)? = nil
  ) async throws -> Message? {
    try await SendsInTurn.$active.withValue(SendsInTurn.active || !byUser) {
      try await resendNow(
        messageId, claimFrom: claimFrom, skipIfHeld: skipIfHeld, byUser: byUser, release: release)
    }
  }

  private func resendNow(
    _ messageId: String, claimFrom: [String], skipIfHeld: Bool, byUser: Bool,
    release: (() -> Void)?
  ) async throws -> Message? {
    guard let existing = try await messageStore.getMessageById(messageId) else { return nil }
    // A deleted message has no content left to send: its peers are told to remove it instead
    if existing.deletedAt != nil { return try MessageMapper.toDomainModel(existing) }
    let conversation = try await conversationStore.getConversationById(existing.conversationId)
    if let conversation, KotlinText.equals(conversation.status, ConversationStatus.closed.rawValue)
    {
      log.warning("Refusing to resend into a closed conversation")
      release?()
      return try MessageMapper.toDomainModel(existing)
    }
    // Nothing but the open goes to a pending whistle's opener DID: the row stays as it is.
    if try await isPendingWhistle(existing.conversationId) {
      log.warning("Refusing to resend into a whistle that is still pending")
      release?()
      return try MessageMapper.toDomainModel(existing)
    }
    if KotlinText.equals(existing.status, MessageStatus.failed.rawValue),
      try await outgoingAttachments.hasItems(messageId),
      try await outgoingAttachments.replayOf(messageId) == .expired
    {
      return try await resendAsNew(messageId)
    }
    let sending = try MessageMapper.toDomainModel(existing).with(status: .sending)

    // A send of a message written earlier: the receiver files it at its own time. Not the user's
    // Retry, which may come days later: filed that far back, it would land out of view
    let expired = OSAllocatedUnfairLock(initialState: false)
    let sent = try await Self.$writtenEarlier.withValue(!byUser) {
      try await tracked(messageId) { holders in
        if skipIfHeld && holders > 1 { return try await getMessage(messageId: messageId) }
        let claimed: Bool
        do {
          claimed =
            try await messageStore.transitionStatus(
              messageId: messageId, from: claimFrom, to: MessageStatus.sending.rawValue) > 0
          // A cancellation that lands once the claim has committed stops the resend here too,
          // before anything is prepared or sent
          if claimed {
            release?()
            try Task.checkCancellation()
          }
        } catch is CancellationError {
          // The claim can commit and the task still see the cancellation, which would leave the
          // row in SENDING with nothing coming to settle it. The settle is a compare-and-set, so it
          // also holds when the claim never reached the database.
          _ = try await uncancelled { try await self.markFailed(sending) }
          throw CancellationError()
        }

        if !claimed { return try await getMessage(messageId: messageId) }
        if !(try await outgoingAttachments.hasItems(messageId)) {
          return try await dispatch(sending)
        }
        switch try await outgoingAttachments.resumeClaimed(messageId) {
        case .dispatch: return try await dispatch(sending, payload: .attachments)
        case .transfer: return try await getMessage(messageId: messageId)
        case .expired:
          expired.withLock { $0 = true }
          return try await markFailed(sending)
        }
      }
    }
    // Its upload lapsed while it waited for the other side: it goes again as a new one
    guard expired.withLock({ $0 }),
      KotlinText.equals(existing.status, MessageStatus.sending.rawValue)
    else { return sent }
    return try await resendAsNew(messageId)
  }

  /// Sends `messageId`, an attachment message past its replay window, again as a new message in
  /// its place (`OutgoingAttachments.resendAsNew(_:)`, `docs/protocols/attachments.md`,
  /// "Lifetimes"), and moves its conversation to the new message's time, as any new message does.
  ///
  /// - Returns: the new message, or, when none was created, `messageId`'s as stored, or nil once it
  ///   is gone.
  private func resendAsNew(_ messageId: String) async throws -> Message? {
    guard let replacementId = try await outgoingAttachments.resendAsNew(messageId) else {
      return try await getMessage(messageId: messageId)
    }
    guard let replacement = try await getMessage(messageId: replacementId) else { return nil }
    try await conversationStore.updateTimestamp(
      conversationId: replacement.conversationId, timestamp: replacement.timestamp,
      now: clock.currentTimeMillis)
    return replacement
  }

  /// The row is `sending` long before this runs, and nothing claims it from another status, so it
  /// registers in `inFlight` before it reads the row and sends nothing while another attempt holds
  /// it: a resend's dispatch of the same descriptor, from the outbox or a user's Retry, sends it
  /// once.
  public func dispatchUploaded(_ messageId: String) async throws -> Message? {
    try await tracked(messageId) { holders in
      if holders > 1 { return try await getMessage(messageId: messageId) }
      guard let existing = try await messageStore.getMessageById(messageId) else { return nil }
      let message = try MessageMapper.toDomainModel(existing)
      if message.status != .sending { return message }
      return try await dispatch(message, payload: .attachments)
    }
  }
}
