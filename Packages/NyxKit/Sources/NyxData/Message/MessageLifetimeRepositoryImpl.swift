import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import os

/// What `MessageLifetimeRepositoryImpl` asks of Navia: the removal of a packed copy, from the
/// Navia that is open right now.
protocol LifetimeNavia: Sendable {
  /// `NaviaManager.removeIfOpen(category:key:)`.
  func removeIfOpen(category: String, key: String) async throws
}

extension NaviaManager: LifetimeNavia {}

/// `MessageLifetimeRepository` over the message stores: nyx-android's
/// `MessageLifetimeRepositoryImpl`.
///
/// ## Expiry
/// A message's clock is `expires_at`, set by the write that starts it: our own message when the
/// mediator takes it (`MessageStore.transitionStatus`), a received one when it is read
/// (`MessageStore.markIncomingAsRead`), one another device of ours sent when it is filed
/// (`SyncApplier`, and `startMissingClocks()` for a row without a time). The sweep removes the due
/// rows `batch` at a time. Each batch is one transaction that
/// 1. collects the file names of the items,
/// 2. leaves a tombstone for a received message, kept `MessageControlOps.tombstoneRetentionMs`, so a resend after a
///    ratchet reset cannot bring it back,
/// 3. blanks the snippet in the rows that quote it,
/// 4. deletes the row, and with it the items, previews, recipients, thumbnail and reactions by
///    foreign key, and the control-outbox rows that name it,
/// 5. clamps the unread counts.
///
/// After the commit, and whatever happens to the caller, the files go, the image cache and the
/// export directory are emptied (a decrypted copy of a deleted item must not outlive it), and the
/// packed copy in Navia's store is removed. Nothing is sent: the peer runs the same clock, and a
/// `blob-delete` on expiry would tell the mediator when it was read.
///
/// ## View once
/// `openViewOnce(messageId:)` is one compare-and-set on `viewed_at` before the item is decrypted.
/// `consumeViewOnce(messageId:)` deletes the item and its file and keeps the row as the "Opened"
/// line. A look that was opened and never closed (a kill, a lock) is finished by
/// `consumeViewOnceBacklog()`, which leaves a message the viewer of this process is still on.
public final class MessageLifetimeRepositoryImpl: MessageLifetimeRepository {
  /// Rows removed per transaction.
  static let batch = 50

  private let messageStore: MessageStore
  private let attachmentStore: AttachmentStore
  private let transaction: any DatabaseTransactionRunner
  private let control: any MessageControlRepository
  private let clock: any NyxClock
  private let deleteFiles: @Sendable ([String]) async -> Void
  private let clearDecrypted: @Sendable () async -> Void
  private let removePacked: @Sendable (String) async throws -> Void
  private let inFlight: SendsInFlight
  private let log: NyxLog

  /// The view-once messages this process has opened and not yet consumed: the viewer is on one, so
  /// the backlog sweep leaves it.
  private let inView = OSAllocatedUnfairLock(initialState: Set<String>())

  /// The repository over the stores and the files. `imageCache`, `exports` and `navia` are built
  /// when a removal first needs them, so building the repository reaches neither a key nor the
  /// database.
  public convenience init(
    messageStore: MessageStore,
    attachmentStore: AttachmentStore,
    transaction: any DatabaseTransactionRunner,
    control: any MessageControlRepository,
    clock: any NyxClock,
    files: AttachmentFileStore,
    imageCache: @escaping @Sendable () -> AttachmentMemoryCache,
    exports: @escaping @Sendable () -> ExportDirectory,
    navia: @escaping @Sendable () -> NaviaManager,
    inFlight: SendsInFlight = SendsInFlight()
  ) {
    self.init(
      messageStore: messageStore, attachmentStore: attachmentStore, transaction: transaction,
      control: control, clock: clock,
      deleteFiles: { await files.deleteFiles($0) },
      clearDecrypted: {
        imageCache().clear()
        await exports().empty()
      },
      removePacked: { id in
        try await navia().removeIfOpen(category: MessageRepositoryImpl.backupCategory, key: id)
      },
      inFlight: inFlight, log: NyxLog(.persistence))
  }

  init(
    messageStore: MessageStore,
    attachmentStore: AttachmentStore,
    transaction: any DatabaseTransactionRunner,
    control: any MessageControlRepository,
    clock: any NyxClock,
    deleteFiles: @escaping @Sendable ([String]) async -> Void,
    clearDecrypted: @escaping @Sendable () async -> Void,
    removePacked: @escaping @Sendable (String) async throws -> Void,
    inFlight: SendsInFlight = SendsInFlight(),
    log: NyxLog
  ) {
    self.messageStore = messageStore
    self.attachmentStore = attachmentStore
    self.transaction = transaction
    self.control = control
    self.clock = clock
    self.deleteFiles = deleteFiles
    self.clearDecrypted = clearDecrypted
    self.removePacked = removePacked
    self.inFlight = inFlight
    self.log = log
  }

  public func startMissingClocks() async throws {
    let started = try await messageStore.startClocksOfSynced(now: clock.currentTimeMillis)
    if started > 0 { log.debug("Started the clock of \(started) synced message(s)") }
  }

  public func observeNextExpiry() -> AsyncThrowingStream<Int64?, any Error> {
    messageStore.observeNextExpiry()
  }

  public func observeViewOnceBacklog() -> AsyncThrowingStream<Int, any Error> {
    messageStore.observeViewOnceBacklog()
  }

  public func expireDue() async throws -> ExpiryResult {
    let now = clock.currentTimeMillis
    var expired = 0
    var skipped = 0
    while true {
      let found = try await messageStore.getDueMessages(now: now, limit: Self.batch)
      if found.isEmpty { break }
      // A row a send attempt holds is left to it: it may be the send of a message that waited,
      // which a delete would cut off
      let due = found.filter { !(KotlinText.equals($0.status, "SENDING") && inFlight.holds($0.id)) }
      skipped += found.count - due.count
      if due.isEmpty { break }
      let removal = try await transaction { [self] in
        var names: [String] = []
        var hadItems = false
        try await messageStore.purgeQueuedCopies(messageIds: due.map(\.id))
        for row in due {
          let items = try await attachmentStore.getAttachmentsForMessage(row.id)
          if !items.isEmpty { hadItems = true }
          names += items.flatMap(TransferStore.filesOf)
          try await MessageControlOps.removeRow(
            messageStore: messageStore, row: row, now: now, purgingCopies: false)
        }
        var seen = Set<CodeUnitKey>()
        for row in due where seen.insert(CodeUnitKey(row.conversationId)).inserted {
          _ = try await messageStore.clampUnreadCount(row.conversationId)
        }
        return Removal(names: names, hadItems: hadItems)
      }
      expired += due.count
      await afterCommit(removal, rows: due)
      if found.count < Self.batch || due.count < found.count { break }
    }
    do {
      _ = try await control.pruneExpired()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The next pass prunes: nothing here depends on it
      log.warning("Pruning the parked ops failed: \(errorTypeName(error))")
    }
    let heldBack = try await messageStore.countHeldBack(now: now) + skipped
    if expired > 0 || heldBack > 0 {
      log.debug("Expiry pass removed \(expired) message(s), \(heldBack) held back")
    }
    return ExpiryResult(expired: expired, heldBack: heldBack)
  }

  /// What a batch collected for the clean-up that follows its commit.
  private struct Removal: Sendable {
    var names: [String]
    var hadItems: Bool
  }

  /// What follows the commit of a batch: it runs to the end even when the caller is cancelled, on
  /// a task the caller's cancellation does not reach.
  private func afterCommit(_ removal: Removal, rows: [MessageRecord]) async {
    let ids = rows.map(\.id)
    await Task { [deleteFiles, clearDecrypted, removePacked, log] in
      await deleteFiles(removal.names)
      if removal.hadItems { await clearDecrypted() }
      // Best effort: the copy of a text is in Navia's store only while Navia is open
      for id in ids {
        do {
          try await removePacked(id)
        } catch {
          log.debug("A packed copy was not removed: \(errorTypeName(error))")
        }
      }
    }.value
  }

  public func openViewOnce(messageId: String) async throws -> ViewOnceOpen {
    // Registered before the commit: the write is what makes the row match the backlog sweep, which
    // runs on another task and must already find the viewer on it
    let registered = inView.withLock { $0.insert(messageId).inserted }
    var opened = false
    defer {
      // Refused, or the write did not finish: this call put no viewer on the message (a look
      // already open keeps its mark)
      if !opened && registered { inView.withLock { _ = $0.remove(messageId) } }
    }
    opened =
      try await messageStore.markViewed(messageId: messageId, viewedAt: clock.currentTimeMillis) > 0
    return opened ? .opened : .refused
  }

  public func consumeViewOnce(messageId: String) async throws {
    inView.withLock { _ = $0.remove(messageId) }
    let names = try await transaction { [self] in
      let names = try await attachmentStore.getAttachmentsForMessage(messageId)
        .flatMap(TransferStore.filesOf)
      _ = try await attachmentStore.deletePreviewsForMessage(messageId)
      _ = try await attachmentStore.deleteForMessage(messageId)
      _ = try await messageStore.clearViewOnceContent(messageId)
      // Looked at once: its copy does not wait for another device
      try await messageStore.purgeQueuedCopy(ofViewOnce: messageId)
      return names
    }
    // The rows are gone: the files go whatever happens to the caller
    await Task { [deleteFiles, clearDecrypted] in
      await deleteFiles(names)
      await clearDecrypted()
    }.value
  }

  public func consumeViewOnceBacklog() async throws -> Int {
    let opened = try await messageStore.getOpenedViewOnceWithItems()
    let sent = try await messageStore.getSentViewOnceReadyToConsume()
    let viewing = inView.withLock { $0 }
    var seen = Set<CodeUnitKey>()
    let ids = (opened + sent).filter {
      seen.insert(CodeUnitKey($0)).inserted && !viewing.contains($0)
    }
    for id in ids { try await consumeViewOnce(messageId: id) }
    return ids.count
  }
}
