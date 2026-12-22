import Foundation
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxPersistence

/// `ForwardAttachmentRepository` over the stores and the attachment files: nyx-android's
/// `ForwardAttachmentRepositoryImpl`.
///
/// A new item is written the way an item of a message sent again past its replay window is
/// (`TransferStore.replace`): `preparing`, its `source_uri` the copy of the source's ciphertext,
/// its `blob_key` the key that copy is read under, its `padded_size` the copy's, and no blob id,
/// digest or upload. The item preparer then reads the copy chunk by chunk, encrypts it under a
/// fresh key and deletes it, so the plaintext is never written out. The source message keeps its
/// own file, key and blob.
///
/// The copies are made before the transaction and deleted again when it fails, and a file is held
/// against the orphan sweep from its creation until a row names it.
public final class ForwardAttachmentRepositoryImpl: ForwardAttachmentRepository, Sendable {
  private let messageStore: MessageStore
  private let conversationStore: ConversationStore
  private let attachmentStore: AttachmentStore
  private let transaction: any DatabaseTransactionRunner
  private let files: AttachmentFileStore
  private let clock: any NyxClock

  public init(
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    attachmentStore: AttachmentStore,
    transaction: any DatabaseTransactionRunner,
    files: AttachmentFileStore,
    clock: any NyxClock = SystemClock()
  ) {
    self.messageStore = messageStore
    self.conversationStore = conversationStore
    self.attachmentStore = attachmentStore
    self.transaction = transaction
    self.files = files
    self.clock = clock
  }

  public func isForwardable(messageId: String) async throws -> Bool {
    for item in try await attachmentStore.getAttachmentsForMessage(messageId)
    where await copyableFile(item) == nil {
      return false
    }
    return true
  }

  public func createForward(_ message: Message, sourceMessageId: String) async throws -> Message? {
    let items = try await attachmentStore.getAttachmentsForMessage(sourceMessageId)
    if items.isEmpty { return nil }
    var sending = message
    sending.status = .sending
    if sending.ttlSecs == nil {
      sending.ttlSecs = MessageControlOps.lifetimeOf(
        try await conversationStore.getConversationById(message.conversationId))
    }

    var copies: [String] = []
    var rows: [AttachmentRecord] = []
    do {
      for item in items {
        guard let source = await copyableFile(item), let copy = await files.copyOf(source) else {
          await abandon(copies)
          return nil
        }
        copies.append(copy)
        rows.append(rowOf(sending, item, copy: copy))
      }
      let created = sending
      let newRows = rows
      try await transaction {
        try await messageStore.insertMessage(MessageMapper.toEntity(created))
        try await conversationStore.updateTimestamp(
          conversationId: created.conversationId, timestamp: created.timestamp,
          now: clock.currentTimeMillis)
        try await attachmentStore.insertAttachments(newRows)
        for (item, row) in zip(items, newRows) {
          if var preview = try await attachmentStore.getPreview(item.id) {
            preview.attachmentId = row.id
            try await attachmentStore.insertPreview(preview)
          }
        }
      }
    } catch {
      // Cancelled or failed: no row names the copies, so they go now rather than at the next sweep
      await abandon(copies)
      throw error
    }
    for copy in copies { files.release(copy) }
    return sending
  }

  /// Deletes the `copies` already made: no row names them.
  private func abandon(_ copies: [String]) async {
    await files.deleteFiles(copies)
    for copy in copies { files.release(copy) }
  }

  /// The file `item` can be copied from: finished, with the key and digest that read and prove it.
  private func copyableFile(_ item: AttachmentRecord) async -> String? {
    guard let file = item.localFile, item.blobKey != nil, item.digest != nil, item.paddedSize > 0,
      await files.exists(file)
    else { return nil }
    return file
  }

  private func rowOf(_ message: Message, _ item: AttachmentRecord, copy: String) -> AttachmentRecord
  {
    AttachmentRecord(
      id: UUID().uuidString.lowercased(),
      messageId: message.id,
      conversationId: message.conversationId,
      messageTimestamp: message.timestamp,
      itemIndex: item.itemIndex,
      kind: item.kind,
      mediaType: item.mediaType,
      filename: item.filename,
      size: item.size,
      paddedSize: item.paddedSize,
      width: item.width,
      height: item.height,
      durationMs: item.durationMs,
      blobKey: item.blobKey,
      sourceUri: copy,
      transferState: TransferState.preparing.rawValue)
  }
}
