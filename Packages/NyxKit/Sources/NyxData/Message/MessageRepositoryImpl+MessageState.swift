import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// What happens to a stored message: failed, settled, delivered, deleted, read, flagged.
extension MessageRepositoryImpl {
  /// Stores a packed copy in Navia for backup and sync. Never fails the send.
  func backUpPackedMessage(_ messageId: String, _ packedMessage: String) async throws {
    do {
      try await navia.insert(category: Self.backupCategory, key: messageId, value: packedMessage)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning("Failed to back up message locally")
    }
  }

  func markFailed(_ message: Message) async throws -> Message {
    try await settle(message, to: .failed)
  }

  /// `markFailed`, except for a message of a whistle that is not closed or of a mailbox chat: that
  /// row stays `sending` for its link to send.
  func markFailedUnlessQueuedForLink(_ message: Message) async throws -> Message {
    if try await isLiveWhistle(message.conversationId) { return message }
    if let entity = try await conversationStore.getConversationById(message.conversationId),
      try await speaksOnOwnLink(ConversationMapper.toDomainModel(entity))
    {
      return message
    }
    return try await markFailed(message)
  }

  /// Ends a send attempt by moving the row from `sending` to `to`, by compare-and-set.
  ///
  /// `dispatch` only ever runs on a `sending` row this process holds in flight, so `sending` is the
  /// one status a settle expects. A row that has already left it was moved by a `delivered`
  /// receipt while the send was in progress (`docs/protocols/whistles.md`, "Messages, receipts and
  /// the ratchet"), or deleted along with its conversation. A receipt proves a recipient holds the
  /// message, so `delivered` outranks both `sent` and a late `failed`, and the row keeps it.
  ///
  /// - Returns: the message as the database now holds it.
  func settle(_ message: Message, to: MessageStatus) async throws -> Message {
    noteResendSettled(message.id, to: to)
    if to == .sent || to == .delivered { await recordSent(message) }
    let moved = try await messageStore.transitionStatus(
      messageId: message.id, from: Self.settleFrom, to: to.rawValue)
    if moved > 0 { return message.with(status: to) }

    log.debug("Send settled after the row had already left SENDING")
    return try await getMessage(messageId: message.id) ?? message.with(status: to)
  }

  /// Records, for a resend of history, that `messageId` was taken (`sent`) or settled `failed`
  /// without an earlier note that the failure was transient (`noteResendOwed(_:)`).
  private func noteResendSettled(_ messageId: String, to status: MessageStatus) {
    let key = CodeUnitKey(messageId)
    switch status {
    case .sent: Self.resendOutcomes?.withLock { $0[key] = .acked }
    case .failed: Self.resendOutcomes?.withLock { $0[key] = $0[key] ?? .refused }
    default: break
    }
  }

  /// Records, for a resend of history, that `messageId` is still owed: the send is about to settle
  /// `failed` for a reason that will pass.
  func noteResendOwed(_ messageId: String) {
    Self.resendOutcomes?.withLock { $0[CodeUnitKey(messageId)] = .owed }
  }

  /// Runs `operation` in a task of its own, which the calling task's cancellation does not reach,
  /// and waits for it: Kotlin's `withContext(NonCancellable)`.
  func uncancelled<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T)
    async throws -> T
  {
    try await Task { try await operation() }.value
  }

  /// Picks the from-set by the type of the message's conversation, then moves the row by
  /// compare-and-set.
  ///
  /// The type is read before the statement, which is safe because a conversation keeps its type
  /// for life; the status, which does change under us, is decided inside the one UPDATE. A row
  /// whose conversation is gone, or carries a type this build does not know, gets the group set,
  /// so `failed` moves only where the conversation is known to have a single recipient.
  public func markDelivered(messageId: String) async throws -> Bool {
    guard let message = try await messageStore.getMessageById(messageId) else { return false }
    let type = try await conversationStore.getConversationById(message.conversationId)?.type
    let singleRecipient =
      type.map {
        KotlinText.equals($0, ConversationType.direct.rawValue)
          || KotlinText.equals($0, ConversationType.whistle.rawValue)
      } ?? false
    return try await messageStore.transitionStatus(
      messageId: messageId,
      from: singleRecipient ? Self.deliverableFromSingleRecipient : Self.deliverableFrom,
      to: MessageStatus.delivered.rawValue) > 0
  }

  /// Moves the row of `recipientDid` for `messageId` to `DELIVERED` by compare-and-set, from
  /// `SENDING`, `SENT` or `FAILED`: the receipt proves that recipient holds the message, so the
  /// outbox owes them nothing more. A message without rows, sent before v11, moves nothing.
  public func markRecipientDelivered(messageId: String, recipientDid: String) async throws -> Bool {
    try await messageStore.transitionRecipientStatus(
      messageId: messageId, recipientDid: recipientDid, from: Self.recipientDeliverableFrom,
      to: MessageRecipientStatus.delivered.rawValue, now: clock.currentTimeMillis) > 0
  }

  /// A soft delete: the content is cleared and the row stays, with every other column as it is
  /// then, its status included.
  ///
  /// An attachment message's items go as well, in the same transaction, and its files after the
  /// commit (`docs/protocols/attachments.md`, "On the device"), and nothing reaches the mediator: a
  /// blob is never deleted after its descriptor left, nor after a fetch, in a direct or group
  /// conversation (the protocol, "Early deletion"), since other members, outbox replays and
  /// redeliveries fetch the same blob. Only a message of ours whose descriptor never left,
  /// `sending` or `failed`, is cancelled instead: its uploaded blobs are deleted, then its rows and
  /// files.
  public func deleteMessage(messageId: String) async throws {
    guard let existingMessage = try await messageStore.getMessageById(messageId) else { return }
    // A message still waiting for its time never left the device: it is cancelled, and nobody is
    // told
    if KotlinText.equals(existingMessage.status, MessageStatus.scheduled.rawValue) {
      _ = try await cancel(messageId)
      return
    }
    if !(try await outgoingAttachments.hasItems(messageId)) {
      try await transaction { [self] in try await markDeleted(existingMessage) }
      return
    }

    if Self.cancellableFrom.contains(where: { KotlinText.equals($0, existingMessage.status) }),
      try await outgoingAttachments.cancel(messageId)
    {
      return
    }
    let messageStore = messageStore
    let outgoingAttachments = outgoingAttachments
    let localFiles = try await transaction {
      guard try await messageStore.getMessageById(messageId) != nil else { return [String]() }
      try await markDeleted(existingMessage)
      return try await outgoingAttachments.deleteItemsOf(messageId)
    }
    try await outgoingAttachments.deleteLocalFiles(localFiles)
  }

  private func markDeleted(_ row: MessageRecord) async throws {
    _ = try await MessageControlOps.eraseInPlace(
      messageStore: messageStore, row: row, now: clock.currentTimeMillis)
  }

  public func markMessagesAsRead(conversationId: String, messageIds: [String]) async throws {
    let marked: [MessageRecord]
    if try await historyOwed.withLock({ $0 })?() == true {
      marked = try await markReadBeforeTheHistory(conversationId, messageIds)
    } else {
      var rows: [MessageRecord] = []
      for messageId in messageIds {
        try await messageStore.updateMessageStatus(
          messageId: messageId, status: MessageStatus.read.rawValue)
        if let row = try await messageStore.getMessageById(messageId) { rows.append(row) }
      }
      try await refreshUnreadCount(conversationId)
      marked = rows
    }
    // The other devices read the chat up to the newest message this call marked, and those named
    let rows = marked.sorted { $0.timestamp < $1.timestamp }
    if let newest = rows.last?.timestamp {
      await syncRecorder.withLock { $0 }?.read(
        conversationId: conversationId, until: newest, wireIds: rows.map(\.wireId))
    }
  }

  /// The count holds messages that are still to come, and those stay unread by it: it only loses
  /// the ones read now.
  private func markReadBeforeTheHistory(
    _ conversationId: String, _ messageIds: [String]
  ) async throws -> [MessageRecord] {
    let ownId = try await currentUserIdOf(conversationId)
    let messageStore = messageStore
    let conversationStore = conversationStore
    return try await transaction {
      var read: [MessageRecord] = []
      for messageId in messageIds {
        guard let row = try await messageStore.getMessageById(messageId),
          !KotlinText.equals(row.senderId, ownId),
          !KotlinText.equals(row.status, MessageStatus.read.rawValue)
        else { continue }
        try await messageStore.updateMessageStatus(
          messageId: messageId, status: MessageStatus.read.rawValue)
        read.append(row)
      }
      if !read.isEmpty {
        try await conversationStore.lowerUnread(conversationId: conversationId, by: read.count)
      }
      return read
    }
  }

  public func markConversationAsRead(conversationId: String) async throws {
    // Opening or reading a chat that was marked unread by hand clears that mark too
    try await conversationStore.setMarkedUnread(ids: [conversationId], marked: false)
    // Without our id nothing tells our messages from theirs, and ours (sending, failed) must not
    // turn read
    let ownId = try await currentUserIdOf(conversationId)
    if KotlinText.isBlank(ownId) { return }
    // Named before they are marked: the newest an item has room for
    let wireIds = try await messageStore.unreadIncomingWireIds(
      conversationId: conversationId, currentUserId: ownId, limit: SyncBody.maxIds)
    let marked = try await messageStore.markIncomingAsRead(
      conversationId: conversationId, currentUserId: ownId)
    try await refreshUnreadCount(conversationId)
    if marked > 0 { await recordRead(conversationId, wireIds: wireIds) }
  }

  public func markConversationsRead(conversationIds: [String]) async throws {
    if conversationIds.isEmpty { return }
    try await transaction {
      for conversationId in conversationIds {
        try await markConversationAsRead(conversationId: conversationId)
      }
    }
  }

  public func setConversationsPinned(conversationIds: [String], pinned: Bool) async throws {
    try await setFlag(conversationIds) {
      try await conversationStore.setPinned(ids: $0, pinned: pinned)
    }
    await recordConversations(conversationIds)
  }

  public func setConversationsMuted(conversationIds: [String], mutedUntil: Int64?) async throws {
    var flipping: [String] = []
    for conversationId in conversationIds
    where try await flipsAlways(conversationId, to: mutedUntil) {
      flipping.append(conversationId)
    }
    try await setFlag(conversationIds) {
      try await conversationStore.setMuted(ids: $0, mutedUntil: mutedUntil)
    }
    // After the commit, as setConversationMuted does for one
    for conversationId in flipping { try await readvertiseOurDidIn(conversationId) }
    await recordConversations(conversationIds)
  }

  public func setConversationsArchived(conversationIds: [String], archived: Bool) async throws {
    try await setFlag(conversationIds) {
      try await conversationStore.setArchived(ids: $0, archived: archived)
    }
    await recordConversations(conversationIds)
  }

  public func setConversationsMarkedUnread(conversationIds: [String], unread: Bool) async throws {
    // Written and told in one task, which the screen's end does not cancel
    try await Task { [self] in
      try await setFlag(conversationIds) {
        try await conversationStore.setMarkedUnread(ids: $0, marked: unread)
      }
      await recordConversations(conversationIds, unread: unread)
    }.value
  }

  public func setConversationsHidden(conversationIds: [String], hidden: Bool) async throws {
    try await setFlag(conversationIds) {
      try await conversationStore.setHidden(ids: $0, hidden: hidden)
    }
  }

  /// Runs `write` over `conversationIds` in chunks of `existingIdsChunk`, in one transaction.
  private func setFlag(
    _ conversationIds: [String], _ write: ([String]) async throws -> Void
  ) async throws {
    if conversationIds.isEmpty { return }
    try await transaction {
      for start in stride(from: 0, to: conversationIds.count, by: Self.existingIdsChunk) {
        try await write(
          Array(conversationIds[start..<min(start + Self.existingIdsChunk, conversationIds.count)]))
      }
    }
  }

  /// Our id in the conversation, from its participants; empty when the conversation is gone or
  /// does not name us.
  private func currentUserIdOf(_ conversationId: String) async throws -> String {
    guard let conversationEntity = try await conversationStore.getConversationById(conversationId)
    else { return "" }
    let conversation = ConversationMapper.toDomainModel(conversationEntity)
    return conversation.participants.first(where: \.isCurrentUser)?.userId ?? ""
  }

  /// Sets the conversation's unread count to what its messages say: those from others that are
  /// not read. Our messages are excluded by our id in the conversation's participants.
  private func refreshUnreadCount(_ conversationId: String) async throws {
    try await conversationStore.recountUnread(
      conversationId: conversationId, currentUserId: try await currentUserIdOf(conversationId))
  }
}
