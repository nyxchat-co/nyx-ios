import Foundation
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// `IncomingAttachmentRepository` over the database (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"): the port of nyx-android's
/// `data/repository/IncomingAttachmentRepositoryImpl.kt`.
///
/// A descriptor is read by `AttachmentDescriptorCodec`: the body by the size it had on the wire,
/// then every item, one failing item dropping the whole message (steps 2 and 3), with the caption
/// limit of the conversation's kind. Step 4 then stores as `REFUSED` every item of a kind this
/// build does not take (`OwnFeatures.receive`), and, in a whistle thread, every organisation item
/// that is not an image of the fixed 2 097 152-byte size class; the message is stored all
/// the same.
///
/// The message is filed like a text: `DELIVERED`, the caption in `content` (empty without one),
/// the kind of its first item as its type (`IMAGE`, `VIDEO`, `AUDIO` for voice, `FILE`), the
/// conversation's timestamp and unread count moved as for a text. Each item gets a row of its own
/// under a random local id, `REMOTE` or `REFUSED`, with the blob id, key and digest that open and
/// check its blob; its thumbnail or waveform goes to `attachment_previews` as it arrived. All of it
/// is one transaction, which also checks the sender's id is not stored yet, so a process death or a failed
/// write leaves either all of it or nothing.
///
/// The descriptor's `timer` is the message's own lifetime (`ttl_secs`, nothing when off) and a
/// `view_once` message is stored with its flag and no preview; the setting a timer teaches the
/// chat is adopted in the same transaction, and a message with a tombstone is not stored.
///
/// A gateway's `fetched` for an item marks its blob for deletion in the same write
/// (`AttachmentStore.setPeerFetchState`) and tells the deletes (`WhistleBlobDeletes`) the message,
/// which send the `blob-delete` outside the inbound handler.
///
/// Nothing about a descriptor reaches a log.
public final class IncomingAttachmentRepositoryImpl: IncomingAttachmentRepository, Sendable {
  private let messageStore: MessageStore
  private let conversationStore: ConversationStore
  private let attachmentStore: AttachmentStore
  private let transaction: any DatabaseTransactionRunner
  private let onFetched: @Sendable (String) throws -> Void
  private let clock: any NyxClock

  /// The repository that tells the deletes `blobDeletes` gives. It is called on the first item
  /// fetched, and what it gives is kept and told of every later one, as Android's `dagger.Lazy`
  /// gets them once; a call that throws keeps nothing, so the next item fetched calls it again.
  /// The deletes run their passes while something holds them: the composition root gives the one
  /// instance the PIN's reschedule wakes, Android's `@Singleton`. `clock` is the "now" a
  /// conversation's stored time is held back to.
  public convenience init(
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    attachmentStore: AttachmentStore,
    transaction: any DatabaseTransactionRunner,
    blobDeletes: @escaping @Sendable () throws -> WhistleBlobDeletes,
    clock: any NyxClock = SystemClock()
  ) {
    let kept = OSAllocatedUnfairLock<WhistleBlobDeletes?>(initialState: nil)
    self.init(
      messageStore: messageStore, conversationStore: conversationStore,
      attachmentStore: attachmentStore, transaction: transaction,
      onFetched: { messageId in
        if let deletes = kept.withLock({ $0 }) {
          deletes.fetched(messageId: messageId)
          return
        }
        // Called outside the lock; of two calls at once, the first result kept is the one told
        let given = try blobDeletes()
        kept.withLock { held in
          let deletes = held ?? given
          held = deletes
          return deletes
        }.fetched(messageId: messageId)
      },
      clock: clock)
  }

  /// The repository with `onFetched`, what runs once a report moved an item to `FETCHED`.
  init(
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    attachmentStore: AttachmentStore,
    transaction: any DatabaseTransactionRunner,
    onFetched: @escaping @Sendable (String) throws -> Void,
    clock: any NyxClock = SystemClock()
  ) {
    self.messageStore = messageStore
    self.conversationStore = conversationStore
    self.attachmentStore = attachmentStore
    self.transaction = transaction
    self.onFetched = onFetched
    self.clock = clock
  }

  public func storeDescriptor(
    conversation: Conversation,
    messageId: String,
    wireId: String,
    senderDid: String,
    body: JSONObject,
    bodyBytes: Int,
    receivedAt: Int64
  ) async throws -> DescriptorStoreResult {
    try await store(
      conversation: conversation, messageId: messageId, wireId: wireId, senderDid: senderDid,
      body: body, bodyBytes: bodyBytes, receivedAt: receivedAt, sentByUs: false)
  }

  /// Stores the descriptor of a message another device of ours sent, as sent by `ourDid`: the row
  /// is `sent`, the unread count does not move, and the items wait to be downloaded like any
  /// others (navia's `docs/protocol.md`, 7.7, `sent`). It is filed at `at`, and its clock runs
  /// from `sentAt`, when it left that device (`MessageControlOps.expiryOfSent`); one whose time is
  /// over is not stored, leaves what the sweep would and answers `.tombstoned`.
  public func storeSentDescriptor(
    conversation: Conversation, messageId: String, wireId: String, ourDid: String,
    body: JSONObject, bodyBytes: Int, at: Int64, sentAt: Int64?
  ) async throws -> DescriptorStoreResult {
    try await store(
      conversation: conversation, messageId: messageId, wireId: wireId, senderDid: ourDid,
      body: body, bodyBytes: bodyBytes, receivedAt: at, sentByUs: true, sentAt: sentAt)
  }

  private func store(
    conversation: Conversation, messageId: String, wireId: String, senderDid: String,
    body: JSONObject, bodyBytes: Int, receivedAt: Int64, sentByUs: Bool, sentAt: Int64? = nil
  ) async throws -> DescriptorStoreResult {
    let isWhistle = conversation.type == .whistle
    let descriptor: AttachmentDescriptor
    switch AttachmentDescriptorCodec.parse(
      body, bodyBytes: bodyBytes, captionLimit: isWhistle ? .whistle : .chat)
    {
    case .valid(let parsed):
      descriptor = parsed
    case .invalid:
      // The handler logs the drop, with a fixed line
      return .invalid
    }
    // The codec takes 1 to 10 items
    guard let first = descriptor.items.first else { return .invalid }

    let message = MessageRecord(
      id: messageId,
      wireId: wireId,
      conversationId: conversation.id,
      senderId: senderDid,
      content: descriptor.text ?? "",
      timestamp: receivedAt,
      status: (sentByUs ? MessageStatus.sent : MessageStatus.delivered).rawValue,
      type: first.kind.messageType.rawValue,
      // The message's own lifetime; its clock starts when the chat is read
      ttlSecs: descriptor.timer.flatMap { $0.secs > 0 ? $0.secs : nil },
      viewOnce: descriptor.viewOnce)
    let items = Self.rowsOf(
      message, descriptor, fromOrganisationToSource: isWhistle)
    let previews = zip(descriptor.items, items).compactMap { item, row in
      item.thumbnail == nil && item.waveform == nil
        ? nil
        : AttachmentPreviewRecord(
          attachmentId: row.id, thumb: item.thumbnail, waveform: item.waveform)
    }

    return try await transaction {
      if try await messageStore.findBySenderAndWireId(senderDid: senderDid, wireId: wireId) != nil {
        return .duplicate
      }
      let now = clock.currentTimeMillis
      if try await messageStore.isTombstoned(senderDid: senderDid, wireId: wireId, now: now) {
        _ = try await messageStore.clampUnreadCount(conversation.id)
        return .tombstoned
      }
      var row = message
      if sentByUs {
        row.expiresAt = MessageControlOps.expiryOfSent(
          in: conversation.type, ttlSecs: row.ttlSecs, sentAt: sentAt, now: now)
      }
      let expired = row.expiresAt.map { $0 <= now } ?? false
      if expired {
        try await MessageControlOps.removeRow(
          messageStore: messageStore, row: row, now: now, purgingCopies: false)
      } else {
        try await messageStore.insertNewMessage(row)
        try await MessageControlOps.applyParked(messageStore: messageStore, stored: row, now: now)
      }
      // The setting its timer teaches, in the same transaction
      if let timer = descriptor.timer {
        _ = try await MessageControlOps.adoptTimer(
          messageStore: messageStore, conversationStore: conversationStore,
          conversationId: conversation.id, timer: timer, byDid: nil, lineAt: receivedAt - 1)
      }
      try await conversationStore.updateTimestamp(
        conversationId: conversation.id, timestamp: receivedAt, now: now)
      if expired { return .tombstoned }
      if !sentByUs { try await conversationStore.incrementUnreadCount(conversation.id) }
      try await attachmentStore.insertAttachments(items)
      for preview in previews { try await attachmentStore.insertPreview(preview) }
      return .stored
    }
  }

  public func applyFetchStatus(messageId: String, items: [Int: PeerFetchState]) async throws
    -> Int
  {
    var moved = 0
    var fetched = false
    for (index, state) in items {
      // No report is not a report: NONE never overwrites the absence of one
      if state == PeerFetchState.none { continue }
      let changed = try await attachmentStore.setPeerFetchState(
        messageId: messageId, itemIndex: index, state: state.rawValue)
      moved += changed
      if changed > 0 && state == .fetched { fetched = true }
    }
    if fetched { try onFetched(messageId) }
    return moved
  }

  /// The row of each item of `descriptor`, under a random local id, `REFUSED` when step 4 refuses
  /// it and `REMOTE` otherwise.
  private static func rowsOf(
    _ message: MessageRecord, _ descriptor: AttachmentDescriptor, fromOrganisationToSource: Bool
  ) -> [AttachmentRecord] {
    descriptor.items.enumerated().map { index, item in
      let refused = AttachmentDescriptorCodec.isRefused(
        item, receivable: OwnFeatures.receive, fromOrganisationToSource: fromOrganisationToSource)
      return AttachmentRecord(
        id: UUID().uuidString.lowercased(),
        messageId: message.id,
        conversationId: message.conversationId,
        messageTimestamp: message.timestamp,
        itemIndex: index,
        kind: item.kind.rawValue,
        mediaType: item.mediaType,
        filename: item.filename,
        size: item.size,
        paddedSize: item.paddedSize,
        width: item.width,
        height: item.height,
        durationMs: item.durationMs,
        blobId: item.blobId,
        blobKey: item.key,
        digest: item.digest,
        transferState: refused ? TransferState.refused.rawValue : TransferState.remote.rawValue)
    }
  }
}
