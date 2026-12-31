import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// Scheduled messages, failed ones and the sweep of messages stuck sending.
extension MessageRepositoryImpl {
  public func storeScheduled(_ message: Message) async throws -> Message {
    precondition(
      message.status == .scheduled && message.scheduledAt != nil, "Not a scheduled message")
    // No conversation bump and no send: the row waits for its time
    return try await storeMessage(message)
  }

  /// The claim is a compare-and-set, and it runs inside `tracked` like every move into `sending`,
  /// so the stale sweep does not mistake the row for a stranded one before its send starts. A text
  /// goes to `dispatch`; an attachment message goes to the transfer layer, which uploads what it
  /// prepared at the schedule and sends the descriptor once every item is uploaded
  /// (`dispatchUploaded(_:)`), and which prepares what is left first. A row of a closed
  /// conversation is failed instead, with no claim, upload or frame.
  public func sendScheduled(_ messageId: String, at: Int64) async throws -> Message? {
    try await tracked(messageId) { holders in
      if holders > 1 { return nil }
      guard let existing = try await messageStore.getMessageById(messageId),
        KotlinText.equals(existing.status, MessageStatus.scheduled.rawValue)
      else { return nil }
      let conversation = try await conversationStore.getConversationById(existing.conversationId)
      if let conversation,
        KotlinText.equals(conversation.status, ConversationStatus.closed.rawValue)
      {
        // A group we left since: the route would refuse it, but only after an attachment's upload
        log.warning("Not sending a scheduled message into a closed conversation")
        _ = try await messageStore.failScheduled(
          messageId: messageId, now: clock.currentTimeMillis)
        return nil
      }
      // The chat's setting now, not the one of the day it was scheduled
      let lifetime = MessageControlOps.lifetimeOf(conversation)
      var claimedRow = try MessageMapper.toDomainModel(existing)
      claimedRow.status = .sending
      claimedRow.timestamp = at
      claimedRow.scheduledAt = nil
      claimedRow.ttlSecs = lifetime
      let sending = claimedRow
      let claimed: Bool
      do {
        claimed =
          try await messageStore.claimScheduled(messageId: messageId, at: at, ttlSecs: lifetime) > 0
        try Task.checkCancellation()
      } catch is CancellationError {
        // The claim can commit and the task still see the cancellation; the settle is a
        // compare-and-set, so it also holds when the claim never reached the database
        _ = try await uncancelled { try await self.markFailed(sending) }
        throw CancellationError()
      }
      if !claimed { return nil }

      try await conversationStore.updateTimestamp(
        conversationId: existing.conversationId, timestamp: at, now: clock.currentTimeMillis)
      if !(try await outgoingAttachments.hasItems(messageId)) {
        _ = try await dispatch(sending)
      } else {
        switch try await outgoingAttachments.resumeClaimed(messageId) {
        case .dispatch: _ = try await dispatch(sending, payload: .attachments)
        case .transfer: break
        case .expired: _ = try await markFailed(sending)
        }
      }
      return sending
    }
  }

  public func dueMessages(now: Int64) async throws -> [Message] {
    try await messageStore.getDueScheduled(now: now).map { try MessageMapper.toDomainModel($0) }
  }

  public func observeNextScheduledAt() -> AsyncThrowingStream<Int64?, any Error> {
    messageStore.observeNextScheduledAt()
  }

  public func reschedule(_ messageId: String, at: Int64) async throws -> Bool {
    try await messageStore.rescheduleScheduled(messageId: messageId, at: at) > 0
  }

  /// A link preview stays only while its link is in the new text, as in the composer; its
  /// thumbnail goes with it otherwise. The row's `editedAt` is untouched: the message was never
  /// sent, so there is no earlier text to mark.
  public func editText(_ messageId: String, text: String) async throws -> Bool {
    try await transaction {
      guard let row = try await messageStore.getMessageById(messageId),
        KotlinText.equals(row.status, MessageStatus.scheduled.rawValue)
      else { return false }
      let preview = LinkPreviewCodec.decodeStored(row.linkPreview).flatMap {
        LinkPreviewCodec.containsCodeUnits(text, $0.url) ? $0 : nil
      }
      let changed =
        try await messageStore.updateScheduledText(
          messageId: messageId, text: text,
          linkPreview: preview.flatMap(LinkPreviewCodec.encodeStored))
        > 0
      if changed && preview == nil { try await messageStore.deleteThumb(messageId: messageId) }
      return changed
    }
  }

  public func cancel(_ messageId: String) async throws -> Bool {
    guard let row = try await messageStore.getMessageById(messageId),
      KotlinText.equals(row.status, MessageStatus.scheduled.rawValue)
    else { return false }
    // Its items and files go through the transfer layer, which stops a preparation under way
    if try await outgoingAttachments.hasItems(messageId) {
      return try await outgoingAttachments.cancel(row.id)
    }
    return try await messageStore.deleteScheduled(messageId: messageId) > 0
  }

  /// Sends `messageId`, a group message that reached somebody, again to its `failed` recipients
  /// who are members now (`docs/protocols/groups.md`, "Reliability"), through the send queue and
  /// the fan-out a first send takes, under the same id: a recipient who already has it drops the
  /// duplicate.
  ///
  /// The message keeps its status, `sent` or `delivered`; only the recipient rows move. Each one
  /// is claimed `FAILED → SENDING` by compare-and-set, so two replays never send a recipient the
  /// same copy, and a recipient whose receipt landed first is not sent it again.
  ///
  /// As in `resend`, only the user's Retry (`byUser`) goes without the time the message was
  /// written.
  public func resendToFailedRecipients(messageId: String, byUser: Bool) async throws -> Bool? {
    guard let existing = try await messageStore.getMessageById(messageId) else { return nil }
    guard
      Self.replayToFailedRecipientsOf.contains(where: { KotlinText.equals($0, existing.status) }),
      existing.deletedAt == nil
    else { return nil }
    guard
      let conversation = try await conversationStore.getConversationById(existing.conversationId)
    else { return nil }
    // A direct chat has recipient rows only when its peer has linked devices
    guard !KotlinText.equals(conversation.type, ConversationType.whistle.rawValue),
      !KotlinText.equals(conversation.type, ConversationType.noteToSelf.rawValue)
    else { return nil }
    if KotlinText.equals(conversation.status, ConversationStatus.closed.rawValue) {
      log.warning("Refusing to resend into a closed conversation")
      return nil
    }
    guard try await owesFailedRecipients(existing.id, conversation: conversation) else {
      return nil
    }

    let withItems = try await outgoingAttachments.hasItems(messageId)
    // A view-once message whose item was consumed has nothing left to send: its text is blank
    if existing.viewOnce && !withItems { return nil }
    let payload: Payload = withItems ? .attachments : .text
    let message = try MessageMapper.toDomainModel(existing)
    _ = try await Self.$noRateLimitHold.withValue(true) {
      try await Self.$writtenEarlier.withValue(!byUser) {
        try await tracked(messageId) { _ in
          try await dispatch(message, payload: payload, toFailedRecipients: true)
        }
      }
    }
    return !(try await owesFailedRecipients(existing.id, conversation: conversation))
  }

  /// Whether `messageId` has a `failed` recipient row whose recipient is a member of
  /// `conversation` now, or a device of one.
  private func owesFailedRecipients(_ messageId: String, conversation: ConversationRecord)
    async throws -> Bool
  {
    let failed = try await messageStore.getRecipients(messageId).filter {
      KotlinText.equals($0.status, MessageRecipientStatus.failed.rawValue)
    }
    if failed.isEmpty { return false }
    let roots =
      if KotlinText.equals(conversation.type, ConversationType.group.rawValue) {
        try await groupRepository.getOtherMemberDids(groupId: conversation.id)
      } else {
        ConversationMapper.toDomainModel(conversation).participants.filter { !$0.isCurrentUser }
          .map(\.userId)
      }
    let members = Set(try await devices.fanOut(roots).map { CodeUnitKey($0.did) })
    return failed.contains { members.contains(CodeUnitKey($0.recipientDid)) }
  }

  public func getFailedMessages() async throws -> [Message] {
    // The store's queries are newest-first; the outbox replays in the order the user wrote them.
    // The two are disjoint: the second lists SENT and DELIVERED messages only. The sort keeps the
    // order of equal timestamps, as Kotlin's `sortedBy` does.
    let rows =
      try await messageStore.getFailedMessages() + messageStore.getMessagesWithFailedRecipients()
    let sorted = rows.enumerated().sorted { lhs, rhs in
      lhs.element.timestamp != rhs.element.timestamp
        ? lhs.element.timestamp < rhs.element.timestamp : lhs.offset < rhs.offset
    }.map(\.element)
    // A row of a whistle that is not closed is not the outbox's: it goes on the whistle's link, and
    // the outbox runs when the main socket connects, which must not dial a whistle's link. Before
    // the accept nothing may be sent at all, so listing it would only spend its retry budget; the
    // flush at the accept sends it, and after it the user's resend does.
    var whistles = Set<CodeUnitKey>()
    var settled = Set<CodeUnitKey>()
    for conversationId in sorted.map(\.conversationId) {
      let key = CodeUnitKey(conversationId)
      if settled.insert(key).inserted, try await isLiveWhistle(conversationId) {
        whistles.insert(key)
      }
    }
    return try MessageMapper.toDomainModels(
      sorted.filter { !whistles.contains(CodeUnitKey($0.conversationId)) })
  }

  /// Settles rows this process can no longer account for.
  ///
  /// Skips anything still in flight, so a slow send in progress is never handed to the outbox
  /// underneath itself. Each row moves by compare-and-set from `sending`, so a row a receipt moved
  /// to `delivered` after the query read it stays delivered and is left out of the count.
  ///
  /// A group message's recipient rows still in `sending` go `failed` with it, and so do the ones a
  /// process death left in `sending` under a message that is `sent` already, from a fan-out or a
  /// replay to failed recipients that never finished. Those are not counted.
  ///
  /// It settles nothing while the mediator refuses this build
  /// (`WebSocketRepository.updateRequired`): a `sending` row is then waiting for the update, not
  /// stranded. A row held for the connection (`holdOrFail`) is queued the same way and is left to
  /// the replay: settling it would show a message written offline as failed, and lift the hold that
  /// keeps the conversation's next sends behind it. A process death empties the hold, so the first
  /// sweep of the next process still settles what the dead one left.
  ///
  /// An attachment message with an item still `PREPARING`, `ENCRYPTED` or `UPLOADING` is the
  /// transfer layer's and is skipped, except one with a `PREPARING` item whose source grant is
  /// gone: it fails with its items (`docs/protocols/attachments.md`, "On the device").
  public func failStaleSendingMessages(
    olderThan: Int64, in chats: @escaping @Sendable (String) async throws -> Bool
  ) async throws -> Int {
    // While the mediator refuses this build nothing could be sent, so a `sending` row is queued,
    // not stranded: it waits for the update, and the sweep that follows it settles the rest
    if webSocketRepository.updateRequired != nil { return 0 }
    let stranded = try await messageStore.getStaleSendingMessages(before: olderThan)
    var settled = 0
    for entity in stranded {
      // Checked as each row comes up rather than once for all: a transfer's descriptor dispatch
      // takes a row that was SENDING already, so it can start while this runs
      if isInFlight(entity.id) || isHeldOffline(entity.id) { continue }
      // Parked for want of a payment token: it waits for the contact, and the chat says why
      if isParked(entity.conversationId) { continue }
      if try await !chats(entity.conversationId) { continue }
      // Queued for the accept, or for the whistle's link, with no retry to wait for: it stays
      // SENDING (Tor may take as long as it likes, and the chat says why)
      if try await isLiveWhistle(entity.conversationId) { continue }
      // Waiting for an Olm session, up to a week: it stays SENDING and goes out when one exists
      if try await awaitsSession(entity) { continue }
      // Waiting for the first invitee to join: it stays SENDING and goes out when one does
      if try await awaitsFirstMember(entity) { continue }
      switch try await outgoingAttachments.staleState(entity.id) {
      case .inTransfer:
        break
      case .sourceLost:
        if try await outgoingAttachments.failForLostSource(entity.id) { settled += 1 }
      case .none:
        let moved = try await messageStore.transitionStatus(
          messageId: entity.id, from: Self.settleFrom, to: MessageStatus.failed.rawValue)
        if moved > 0 {
          _ = try await messageStore.failSendingRecipients(
            messageId: entity.id, now: clock.currentTimeMillis)
        }
        settled += moved
      }
    }
    for messageId in try await messageStore.getMessagesWithStaleSendingRecipients(before: olderThan)
    {
      // A row claimed since the query is newer than the bound, so the statement leaves it
      if isInFlight(messageId) || isHeldOffline(messageId) { continue }
      guard let row = try await messageStore.getMessageById(messageId),
        try await chats(row.conversationId)
      else { continue }
      _ = try await messageStore.failStaleSendingRecipients(
        messageId: messageId, before: olderThan, now: clock.currentTimeMillis)
    }
    if settled > 0 {
      // A count only: conversation ids and bodies are the metadata this app protects.
      log.warning("Recovered \(settled) message(s) stranded in SENDING")
    }
    return settled
  }
}
