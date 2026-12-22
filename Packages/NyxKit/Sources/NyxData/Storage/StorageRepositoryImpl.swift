import Foundation
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence

/// `StorageRepository` over the message tables and the attachment files: the port of nyx-android's
/// `StorageRepositoryImpl`.
///
/// Sizes: the total of the media is a walk over `attachments/` (it also counts files no row names
/// yet and every `.part`); a chat's media is the on-disk length of the files its items name. The
/// `padded_size` column is the blob's length without the envelope and says nothing of a partial
/// download, so it is not summed. A chat's message count is a database count.
///
/// Removing media never touches a message row. A received item the mediator still holds (under
/// `AppConstants.Attachments.blobRetention`) goes back to `REMOTE` with its blob key, so a tap
/// fetches it again; our own item, a received one past that, and one with no blob to fetch (a note
/// to self) ends `EXPIRED` ("no longer available"). Auto-delete and a clear follow the exclusions of `MessageStore`'s
/// `autoDeletableMessage` and `clearableMessage`; what they delete is followed by `compact`, which
/// gives the disk back, and by the removal of the packed copy of each message from Navia's store.
public final class StorageRepositoryImpl: StorageRepository {
  /// Finished items: received and downloaded, or our own after the upload.
  private static let removableStates = [
    TransferState.available.rawValue, TransferState.uploaded.rawValue,
  ]

  private let attachmentStore: AttachmentStore
  private let messageStore: MessageStore
  private let conversationStore: ConversationStore
  private let files: AttachmentFileStore
  private let footprint: StorageFootprint
  private let transaction: any DatabaseTransactionRunner
  private let outgoing: @Sendable () throws -> any OutgoingAttachments
  private let clock: any NyxClock
  private let compact: @Sendable () async -> Void
  private let removePacked: @Sendable (String) async throws -> Void
  private let log = NyxLog(.persistence)

  /// The repository over the stores and the files; `outgoing` and `navia` are built when a clear
  /// first needs them. `compact` frees the disk the deleted rows held and never fails.
  public convenience init(
    attachmentStore: AttachmentStore,
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    files: AttachmentFileStore,
    footprint: StorageFootprint,
    transaction: any DatabaseTransactionRunner,
    outgoing: @escaping @Sendable () throws -> any OutgoingAttachments,
    clock: any NyxClock,
    navia: @escaping @Sendable () -> NaviaManager,
    compact: @escaping @Sendable () async -> Void
  ) {
    self.init(
      attachmentStore: attachmentStore, messageStore: messageStore,
      conversationStore: conversationStore, files: files, footprint: footprint,
      transaction: transaction, outgoing: outgoing, clock: clock,
      removePacked: { id in
        try await navia().removeIfOpen(category: MessageRepositoryImpl.backupCategory, key: id)
      },
      compact: compact)
  }

  init(
    attachmentStore: AttachmentStore,
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    files: AttachmentFileStore,
    footprint: StorageFootprint,
    transaction: any DatabaseTransactionRunner,
    outgoing: @escaping @Sendable () throws -> any OutgoingAttachments,
    clock: any NyxClock,
    removePacked: @escaping @Sendable (String) async throws -> Void,
    compact: @escaping @Sendable () async -> Void
  ) {
    self.attachmentStore = attachmentStore
    self.messageStore = messageStore
    self.conversationStore = conversationStore
    self.files = files
    self.footprint = footprint
    self.transaction = transaction
    self.outgoing = outgoing
    self.clock = clock
    self.removePacked = removePacked
    self.compact = compact
  }

  public func totals() async throws -> StorageTotals {
    StorageTotals(
      messagesBytes: footprint.databaseBytes(),
      mediaBytes: await files.attachmentsBytes(),
      cacheBytes: footprint.cacheBytes() &+ (await files.tmpBytes()))
  }

  public func chatUsages() async throws -> [ChatStorageUsage] {
    var counts: [CodeUnitKey: Int] = [:]
    for row in try await messageStore.getMessageCounts() {
      counts[CodeUnitKey(row.conversationId)] = row.messageCount
    }
    let bytes = try await mediaBytesByConversation()
    let conversations = try await firstValue(of: conversationStore.getVisibleConversations())
    let usages =
      conversations
      .map { entity -> ChatStorageUsage in
        let domain = ConversationMapper.toDomainModel(entity)
        let key = CodeUnitKey(entity.id)
        return ChatStorageUsage(
          conversationId: entity.id, name: domain.displayName, type: domain.type,
          messageCount: counts[key] ?? 0, mediaBytes: bytes[key] ?? 0)
      }
      .filter { $0.messageCount > 0 || $0.mediaBytes > 0 }
    // Most media first, then most messages; a stable sort, so equal chats keep the list's order
    return usages.enumerated()
      .sorted { left, right in
        if left.element.mediaBytes != right.element.mediaBytes {
          return left.element.mediaBytes > right.element.mediaBytes
        }
        if left.element.messageCount != right.element.messageCount {
          return left.element.messageCount > right.element.messageCount
        }
        return left.offset < right.offset
      }
      .map(\.element)
  }

  public func chatUsage(conversationId: String) async throws -> ChatStorageUsage? {
    guard let entity = try await conversationStore.getConversationById(conversationId) else {
      return nil
    }
    let domain = ConversationMapper.toDomainModel(entity)
    let counts = try await messageStore.getMessageCounts()
    let ours = counts.first { KotlinText.equals($0.conversationId, conversationId) }
    let count = ours?.messageCount ?? 0
    let bytes = try await mediaBytesByConversation()[CodeUnitKey(conversationId)] ?? 0
    return ChatStorageUsage(
      conversationId: entity.id, name: domain.displayName, type: domain.type, messageCount: count,
      mediaBytes: bytes)
  }

  private func mediaBytesByConversation() async throws -> [CodeUnitKey: Int64] {
    var sizes: [CodeUnitKey: Int64] = [:]
    for row in try await attachmentStore.getLocalFilesByConversation() {
      sizes[CodeUnitKey(row.conversationId), default: 0] &+= await files.sizeOf(row.localFile)
    }
    return sizes
  }

  public func removeMedia(olderThan: Int64, conversationId: String?) async throws -> MediaRemoval {
    try await removeMedia(olderThan: olderThan, conversationId: conversationId, compacting: true)
  }

  /// `compacting` is false for a caller that compacts once itself, after more deletes.
  private func removeMedia(olderThan: Int64, conversationId: String?, compacting: Bool)
    async throws -> MediaRemoval
  {
    let now = clock.currentTimeMillis
    let rows = try await attachmentStore.getRemovableMedia(
      before: olderThan, states: Self.removableStates, conversationId: conversationId, now: now)
    var items = 0
    var bytes: Int64 = 0
    var removed: [String] = []
    // A failure part-way still deletes the files of the rows already settled: the rows are gone
    // from them, so nothing else would
    do {
      for row in rows {
        guard let name = row.localFile else { continue }
        let size = await files.sizeOf(name)
        // The row first, the file after: a crash in between leaves a file the orphan sweep deletes
        let moved = try await attachmentStore.markMediaRemoved(
          attachmentId: row.id, localFile: name, from: Self.removableStates,
          to: stateAfterRemoval(row, now: now).rawValue, dropBlob: !row.fetchable)
        if moved > 0 {
          removed.append(name)
          items += 1
          bytes &+= size
        }
      }
    } catch {
      await finishRemoval(files: removed, packed: [], compacting: compacting && !removed.isEmpty)
      throw error
    }
    await finishRemoval(files: removed, packed: [], compacting: compacting && !removed.isEmpty)
    return MediaRemoval(items: items, bytes: bytes)
  }

  /// Our own item, whose blob only the receivers fetch, and a received one past what the mediator
  /// keeps, end `EXPIRED` ("no longer available"); only a received one the mediator still holds
  /// goes back to `REMOTE` for a new download.
  private func stateAfterRemoval(_ row: RemovableMediaRow, now: Int64) -> TransferState {
    if !row.fetchable || !KotlinText.equals(row.transferState, TransferState.available.rawValue) {
      return .expired
    }
    let since = row.uploadedAt ?? row.messageTimestamp
    return now &- since < AppConstants.Attachments.blobRetention.wholeMilliseconds
      ? .remote : .expired
  }

  public func clearChat(conversationId: String) async throws -> ClearChatResult {
    // A failed message with items is cancelled, which deletes the blobs it uploaded
    var cancelled = 0
    for id in try await messageStore.getFailedMessageIdsWithItems(conversationId) {
      if try await outgoing().cancel(id) { cancelled += 1 }
    }
    var names: [String] = []
    var gone: [DeletedMessageRow] = []
    let now = clock.currentTimeMillis
    let deleted = try await transaction {
      names += try await messageStore.getClearableItems(conversationId, now: now).flatMap(
        TransferStore.filesOf)
      gone = try await messageStore.clearableMessages(conversationId: conversationId, now: now)
      try await MessageControlOps.tombstoneReceived(
        messageStore: messageStore, gone: gone, now: now)
      try await MessageControlOps.removeQuotesOf(messageStore: messageStore, gone: gone)
      let count = try await messageStore.deleteClearableMessages(conversationId, now: now)
      _ = try await messageStore.clampUnreadCount(conversationId)
      return count
    }
    var bytes: Int64 = 0
    for name in names { bytes &+= await files.sizeOf(name) }
    await finishRemoval(
      files: names, packed: Self.ownIds(gone), compacting: !names.isEmpty || !gone.isEmpty)
    return ClearChatResult(messages: deleted + cancelled, mediaBytes: bytes)
  }

  public func autoDelete(olderThan: Int64) async throws -> AutoDeleteResult {
    let media = try await removeMedia(olderThan: olderThan, conversationId: nil, compacting: false)
    var names: [String] = []
    var gone: [DeletedMessageRow] = []
    let now = clock.currentTimeMillis
    let deleted = try await transaction {
      names += try await messageStore.getAutoDeletableItems(before: olderThan, now: now).flatMap(
        TransferStore.filesOf)
      gone = try await messageStore.autoDeletableMessages(before: olderThan, now: now)
      try await MessageControlOps.tombstoneReceived(
        messageStore: messageStore, gone: gone, now: now)
      try await MessageControlOps.removeQuotesOf(messageStore: messageStore, gone: gone)
      let count = try await messageStore.deleteAutoDeletableMessages(
        before: olderThan, now: now)
      if count > 0 { _ = try await messageStore.clampUnreadCounts() }
      return count
    }
    await finishRemoval(
      files: names, packed: Self.ownIds(gone),
      compacting: media.items > 0 || !names.isEmpty || !gone.isEmpty)
    return AutoDeleteResult(media: media, messages: deleted)
  }

  /// The messages of ours among `rows`, the only ones with a packed copy in Navia's store: a
  /// received message has a local id apart from the one it travelled under.
  private static func ownIds(_ rows: [DeletedMessageRow]) -> [String] {
    rows.filter { KotlinText.equals($0.wireId, $0.id) }.map(\.id)
  }

  /// What follows the commit of a removal: the files go, whatever happens to the caller; then, as
  /// long as the caller is not cancelled, the packed copies leave Navia's store and, when
  /// `compacting`, the disk the rows held is given back (`compact`). A failure of a packed copy
  /// or of the compaction is logged and goes no further.
  private func finishRemoval(files names: [String], packed: [String], compacting: Bool) async {
    await files.deleteFiles(names)
    for id in packed {
      if Task.isCancelled { return }
      do {
        try await removePacked(id)
      } catch {
        log.debug("A packed copy was not removed: \(errorTypeName(error))")
      }
    }
    if compacting && !Task.isCancelled { await compact() }
  }
}
