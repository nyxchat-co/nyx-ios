import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// `MessageDeletionRepository` over the stores.
///
/// ## Erasing a message in place
/// `erase` is the one write that turns a message into its placeholder, for a `message-delete`
/// frame that arrives and for a delete for everyone of ours: the row's text, preview, quote and
/// references are cleared and `deleted_at` is stamped by a compare-and-set, so a second erase
/// changes nothing; the items and their previews, the thumbnail, the reactions, the parked ops and
/// the outbox rows that name the message go; and the rows that quote it lose their snippet. All of
/// it is in the caller's transaction. The item files are deleted after the commit, and the
/// decrypted caches emptied, as expiry does (`MessageLifetimeRepositoryImpl`).
///
/// ## Delete for me
/// The row goes (`MessageControlOps.removeRow`); a received message leaves a tombstone, so a
/// redelivery or a resend after a ratchet reset does not bring it back. The control-outbox rows
/// that ask the peers to delete a message of ours stay, even when the placeholder of it goes. A
/// message with a whistle blob still owed a delete on the mediator stays, as it does in a clear
/// (`MessageStore.getIdsHoldingBlobDebt`), and is counted as kept.
///
/// ## Delete for everyone
/// Every row is erased and the control outbox is told who is owed the delete, in one transaction. A
/// message still scheduled never left the device, so it is cancelled like a delete for me and no
/// delete is queued for it. A message whose descriptor may not have left yet is cancelled first,
/// the way a delete of it was always handled (`OutgoingAttachments.cancel(_:)`), and is still owed
/// to its peers, since a failed send may have left the device. Each call runs to the end whatever
/// becomes of its caller, and so does what follows the commit: the packed copy in Navia's store,
/// the files and the uploaded blobs. A blob that cannot be deleted at once is left to the
/// mediator's retention.
public final class MessageDeletionRepositoryImpl: MessageDeletionRepository {
  /// The Navia category a text message's packed copy is kept in, under the message id.
  private static let packedCategory = MessageRepositoryImpl.backupCategory

  /// Ids per read, under SQLite's limit on bound variables.
  private static let idChunk = 500

  /// How long the blobs of a deleted message are given to be deleted on the mediator: past it they
  /// expire on their own.
  private static let blobDeleteTimeout = Duration.seconds(10)

  /// The statuses of a message of ours whose descriptor may not have left: a delete cancels it.
  private static let cancellableFrom = [MessageStatus.sending, .failed].map(\.rawValue)

  /// `cancellableFrom` and a message waiting for its time, whose preparation a delete stops and
  /// whose files and grants it releases.
  private static let stoppableFrom = cancellableFrom + [MessageStatus.scheduled.rawValue]

  private let messageStore: MessageStore
  private let attachmentStore: AttachmentStore
  private let conversationStore: ConversationStore
  private let groupMemberStore: GroupMemberStore
  private let outboxStore: MessageControlOutboxStore
  private let outgoingAttachments: any OutgoingAttachments
  private let transaction: any DatabaseTransactionRunner
  private let clock: any NyxClock
  private let deleteFiles: @Sendable ([String]) async -> Void
  private let clearDecrypted: @Sendable () async -> Void
  private let removePacked: @Sendable (String) async throws -> Void
  private let deleteBlobs: @Sendable ([String]) async -> Void
  private let deleteWhistleBlobs:
    @Sendable (_ conversationId: String, _ blobIds: [String]) async ->
      Void
  private let waitsForOwnDid: @Sendable (_ conversationId: String) async throws -> Bool
  private let accountOf: @Sendable (_ conversationId: String) async -> BlobAccount
  private let deleteMailboxBlobs:
    @Sendable (_ mailboxDid: String, _ blobIds: [String]) async -> Void
  private let clearAlerts: @Sendable (Set<NotificationKind>) -> Void
  private let log: NyxLog
  private let syncRecorder = OSAllocatedUnfairLock<(any SyncRecording)?>(initialState: nil)

  /// Whose blobs a chat's are.
  enum BlobAccount: Sendable, Hashable {
    case main
    case mailbox(String)
    /// The store cannot tell, or the chat waits for a DID of this device: nothing is asked, so
    /// nothing goes on the wrong account.
    case untold
  }

  /// The repository over the stores and the files. `imageCache`, `exports`, `navia` and `grants`
  /// are built when a removal first needs them, so building the repository reaches neither a key
  /// nor the database.
  public convenience init(
    messageStore: MessageStore,
    attachmentStore: AttachmentStore,
    conversationStore: ConversationStore,
    groupMemberStore: GroupMemberStore,
    outboxStore: MessageControlOutboxStore,
    outgoingAttachments: any OutgoingAttachments,
    transaction: any DatabaseTransactionRunner,
    clock: any NyxClock,
    files: AttachmentFileStore,
    imageCache: @escaping @Sendable () -> AttachmentMemoryCache,
    exports: @escaping @Sendable () -> ExportDirectory,
    navia: @escaping @Sendable () -> NaviaManager,
    grants: @escaping @Sendable () -> any BlobGrants,
    whistleLanes: @escaping @Sendable () -> any WhistleBlobLanes,
    mailboxStore: MailboxStore,
    mailboxLinkUps: @escaping @Sendable () -> AsyncStream<String>,
    waitsForOwnDid: @escaping @Sendable (_ conversationId: String) async throws -> Bool,
    clearer: @escaping @Sendable () -> any IncomingNotificationsClearer
  ) {
    let mailboxBlobs = MailboxBlobDeletes(lanes: whistleLanes, linkUps: mailboxLinkUps)
    self.init(
      messageStore: messageStore, attachmentStore: attachmentStore,
      conversationStore: conversationStore, groupMemberStore: groupMemberStore,
      outboxStore: outboxStore, outgoingAttachments: outgoingAttachments,
      transaction: transaction, clock: clock, waitsForOwnDid: waitsForOwnDid,
      deleteFiles: { await files.deleteFiles($0) },
      clearDecrypted: {
        imageCache().clear()
        await exports().empty()
      },
      removePacked: { id in
        try await navia().removeIfOpen(category: Self.packedCategory, key: id)
      },
      deleteBlobs: { blobIds in
        for blobId in blobIds { _ = try? await grants().delete(blobId: blobId) }
      },
      // A whistle thread's blob is the whistle account's, and a mailbox chat's the mailbox's: its
      // delete goes on that account's link, never the main socket
      deleteWhistleBlobs: { conversationId, blobIds in
        guard let lane = try? await whistleLanes().laneOf(conversationId: conversationId)
        else { return }
        for blobId in blobIds { _ = try? await lane.grants.delete(blobId: blobId) }
      },
      accountOf: { conversationId in
        do {
          let did = try await mailboxStore.runningMailbox(conversation: conversationId)
          return did.map(BlobAccount.mailbox) ?? .main
        } catch {
          return .untold
        }
      },
      deleteMailboxBlobs: { did, blobIds in await mailboxBlobs.delete(blobIds, of: did) },
      clearAlerts: { clearer().clearIncoming($0) },
      log: NyxLog(.persistence))
  }

  init(
    messageStore: MessageStore,
    attachmentStore: AttachmentStore,
    conversationStore: ConversationStore,
    groupMemberStore: GroupMemberStore,
    outboxStore: MessageControlOutboxStore,
    outgoingAttachments: any OutgoingAttachments,
    transaction: any DatabaseTransactionRunner,
    clock: any NyxClock,
    waitsForOwnDid: @escaping @Sendable (_ conversationId: String) async throws -> Bool,
    deleteFiles: @escaping @Sendable ([String]) async -> Void,
    clearDecrypted: @escaping @Sendable () async -> Void,
    removePacked: @escaping @Sendable (String) async throws -> Void,
    deleteBlobs: @escaping @Sendable ([String]) async -> Void,
    deleteWhistleBlobs:
      @escaping @Sendable (_ conversationId: String, _ blobIds: [String]) async ->
      Void = { _, _ in },
    accountOf: @escaping @Sendable (_ conversationId: String) async -> BlobAccount = { _ in
      .main
    },
    deleteMailboxBlobs:
      @escaping @Sendable (_ mailboxDid: String, _ blobIds: [String]) async -> Void = { _, _ in },
    clearAlerts: @escaping @Sendable (Set<NotificationKind>) -> Void = { _ in },
    log: NyxLog
  ) {
    self.messageStore = messageStore
    self.attachmentStore = attachmentStore
    self.conversationStore = conversationStore
    self.groupMemberStore = groupMemberStore
    self.outboxStore = outboxStore
    self.outgoingAttachments = outgoingAttachments
    self.transaction = transaction
    self.clock = clock
    self.waitsForOwnDid = waitsForOwnDid
    self.deleteFiles = deleteFiles
    self.clearDecrypted = clearDecrypted
    self.removePacked = removePacked
    self.deleteBlobs = deleteBlobs
    self.deleteWhistleBlobs = deleteWhistleBlobs
    self.accountOf = accountOf
    self.deleteMailboxBlobs = deleteMailboxBlobs
    self.clearAlerts = clearAlerts
    self.log = log
  }

  public func applyDelete(conversationId: String, authorDid: String, wireIds: [String])
    async throws -> RemoteDeleteResult
  {
    try await uninterrupted { [self] in
      let now = clock.currentTimeMillis
      let gone = Gone()
      var erased = 0
      var tombstoned = 0
      try await transaction { [self] in
        var rows: [MessageRecord] = []
        for wireId in wireIds {
          let row = try await messageStore.findBySenderAndWireId(
            senderDid: authorDid, wireId: wireId)
          guard let row else {
            try await MessageControlOps.writeTombstone(
              messageStore: messageStore, conversationId: conversationId, senderDid: authorDid,
              wireId: wireId, now: now)
            tombstoned += 1
            continue
          }
          if !KotlinText.equals(row.conversationId, conversationId)
            || !MessageControlOps.isTargetable(row)
          {
            continue
          }
          rows.append(row)
        }
        try await messageStore.purgeQueuedCopies(messageIds: rows.map(\.id))
        for row in rows {
          if try await erase(row, now: now, gone: gone) { erased += 1 }
        }
      }
      await afterCommit(gone)
      if erased > 0 || tombstoned > 0 {
        log.debug("Delete from a peer: erased=\(erased) tombstoned=\(tombstoned)")
      }
      return RemoteDeleteResult(erased: erased, tombstoned: tombstoned)
    }
  }

  public func applyDeleteAllFrom(conversationId: String, authorDid: String) async throws
    -> RemoteDeleteResult
  {
    let wireIds = try await messageStore.getWireIdsBy(
      conversationId: conversationId, authorDid: authorDid)
    if wireIds.isEmpty { return RemoteDeleteResult(erased: 0, tombstoned: 0) }
    return try await applyDelete(
      conversationId: conversationId, authorDid: authorDid, wireIds: wireIds)
  }

  public func leftoversOf(conversationId: String) async throws -> ConversationLeftovers {
    let unread = try await conversationStore.getConversationById(conversationId)?.unreadCount ?? 0
    let blobIds = distinct(try await messageStore.getOwnBlobIds(conversationId: conversationId))
    let hadUnread = unread > 0
    if await isWhistleThread(conversationId) {
      return ConversationLeftovers(blobIds: blobIds, hadUnread: hadUnread, ownLane: true)
    }
    switch await blobAccount(conversationId) {
    case .main:
      return ConversationLeftovers(blobIds: blobIds, hadUnread: hadUnread)
    case .mailbox(let did):
      return ConversationLeftovers(
        blobIds: blobIds, hadUnread: hadUnread, ownLane: true, mailbox: did)
    case .untold:
      return ConversationLeftovers(blobIds: [], hadUnread: hadUnread)
    }
  }

  public func clearLeftovers(
    conversationId: String, leftovers: ConversationLeftovers, withdrawNotifications: Bool
  ) async {
    // Nothing of the conversation's rows is left to delete: the notifications and the blobs only
    await Task { [self] in
      let gone = Gone()
      // The account the leftovers name, read while the chat stood and by which its blobs were
      // picked: once it is deleted nothing names it
      if let did = leftovers.mailbox {
        gone.mailboxBlobIds[did] = leftovers.blobIds
      } else if leftovers.ownLane {
        gone.whistleBlobIds[conversationId] = leftovers.blobIds
      } else {
        gone.blobIds += leftovers.blobIds
      }
      if withdrawNotifications && leftovers.hadUnread { gone.releasedUnread = true }
      if gone.releasedUnread { await dropStaleAlerts() }
      await deleteBlobsOf(gone)
    }.value
  }

  private func isWhistleThread(_ conversationId: String) async -> Bool {
    let conversation = try? await conversationStore.getConversationById(conversationId)
    return KotlinText.equals(conversation?.type ?? "", ConversationType.whistle.rawValue)
  }

  public func deleteForMe(conversationId: String, messageIds: [String]) async throws
    -> DeleteForMeResult
  {
    try await uninterrupted { [self] in
      let now = clock.currentTimeMillis
      let ids = distinct(messageIds)
      // A whistle source's item whose blob is still owed a delete keeps its row, as a clear does:
      // the row carries the debt, and a fetch report or the blob delete finds it there
      var indebted = Set<CodeUnitKey>()
      for chunk in chunks(ids) {
        indebted.formUnion(
          try await messageStore.getIdsHoldingBlobDebt(
            conversationId: conversationId, messageIds: chunk, now: now
          ).map(CodeUnitKey.init))
      }
      let rows = try await rowsOf(conversationId, ids).filter {
        !KotlinText.equals($0.type, MessageType.system.rawValue)
      }
      let kept = rows.filter { indebted.contains(CodeUnitKey($0.id)) }.count
      let removable = rows.filter { !indebted.contains(CodeUnitKey($0.id)) }

      // A message of ours still being sent stops first: its uploads are cancelled with their blobs,
      // and so is one waiting for its time, whose preparation runs ahead of it
      var removed = 0
      for row in removable where isOurs(row) && isStoppable(row) {
        if try await outgoingAttachments.hasItems(row.id),
          try await outgoingAttachments.cancel(row.id)
        {
          removed += 1
        }
      }

      let gone = Gone()
      try await transaction { [self] in
        try await messageStore.purgeQueuedCopies(messageIds: removable.map(\.id))
        for stale in removable {
          // Gone already: cancelled just now, or removed by another path
          guard let row = try await messageStore.getMessageById(stale.id) else { continue }
          let items = try await attachmentStore.getAttachmentsForMessage(row.id)
          if !items.isEmpty { gone.hadItems = true }
          gone.files += items.flatMap(TransferStore.filesOf)
          gone.packed.append(row.id)
          if MessageControlOps.isUnreadIncoming(row) { gone.releasedUnread = true }
          try await MessageControlOps.removeRow(
            messageStore: messageStore, row: row, now: now, purgingCopies: false)
          removed += 1
        }
        _ = try await messageStore.clampUnreadCount(conversationId)
      }
      await afterCommit(gone)
      await syncRecorder.withLock { $0 }?.localDelete(
        conversationId: conversationId, wireIds: removable.map(\.wireId))
      return DeleteForMeResult(removed: removed, kept: kept)
    }
  }

  /// Tells the other devices of the account about a delete for me made here (`SyncRecording`).
  public func setSyncRecorder(_ recorder: any SyncRecording) {
    syncRecorder.withLock { $0 = recorder }
  }

  public func deleteForEveryone(conversationId: String, messageIds: [String]) async throws -> Int {
    try await uninterrupted { [self] in
      let ids = distinct(messageIds)
      if ids.isEmpty { return 0 }
      guard let entity = try await conversationStore.getConversationById(conversationId) else {
        return 0
      }
      let conversation = ConversationMapper.toDomainModel(entity)
      guard takesDeleteForEveryone(conversation),
        let ourDid = try await ourDidIn(conversation)
      else { return 0 }

      let rows = try await rowsOf(conversationId, ids)
      if rows.count != ids.count || rows.contains(where: { !isEligible($0, ourDid: ourDid) }) {
        return 0
      }

      // A message whose descriptor may not have left: cancelled with its blobs, and still owed to
      // the peers, since its descriptor may have reached them (a lost ACK, a fan-out part way). The
      // recipients are read first: cancelling takes the recipient rows with the message.
      var cancelled: [CodeUnitKey: [String]] = [:]
      // A message still waiting for its time never left the device: it is cancelled, and nobody is
      // told
      var cancelledWaiting = Set<CodeUnitKey>()
      for row in rows {
        if KotlinText.equals(row.status, MessageStatus.scheduled.rawValue) {
          if try await outgoingAttachments.hasItems(row.id),
            try await outgoingAttachments.cancel(row.id)
          {
            cancelledWaiting.insert(CodeUnitKey(row.id))
          }
          continue
        }
        guard Self.cancellableFrom.contains(where: { KotlinText.equals($0, row.status) }),
          try await outgoingAttachments.hasItems(row.id)
        else { continue }
        let owed = try await recipientsOf(conversation, row: row, ourDid: ourDid)
        if try await outgoingAttachments.cancel(row.id) { cancelled[CodeUnitKey(row.id)] = owed }
      }

      let now = clock.currentTimeMillis
      let gone = Gone()
      var deleted = 0
      try await transaction { [self] in
        try await messageStore.purgeQueuedCopies(messageIds: rows.map(\.id))
        for row in rows {
          if KotlinText.equals(row.status, MessageStatus.scheduled.rawValue) {
            var settled = cancelledWaiting.contains(CodeUnitKey(row.id))
            if !settled { settled = try await messageStore.deleteScheduled(messageId: row.id) > 0 }
            if settled { deleted += 1 }
            continue
          }
          // A cancelled message is gone with its blobs; the peers that may hold its descriptor are
          // still owed the delete
          if let cancelledFor = cancelled[CodeUnitKey(row.id)] {
            try await messageStore.deleteControlOutboxExceptDeletesFor(
              senderDid: row.wireSenderId, wireId: row.wireId)
            gone.packed.append(row.id)
            for recipient in cancelledFor {
              try await queue(
                conversationId: conversationId, row: row, recipient: recipient, now: now)
            }
            deleted += 1
            continue
          }
          if !(try await erase(row, now: now, gone: gone)) { continue }
          gone.packed.append(row.id)
          for recipient in try await recipientsOf(conversation, row: row, ourDid: ourDid) {
            try await queue(
              conversationId: conversationId, row: row, recipient: recipient, now: now)
          }
          deleted += 1
        }
      }
      await afterCommit(gone)
      return deleted
    }
  }

  /// Runs `body` on a task the caller's cancellation does not reach: a delete the user confirmed,
  /// or a frame the journal handed over, is finished once begun.
  private func uninterrupted<T: Sendable>(_ body: @escaping @Sendable () async throws -> T)
    async throws -> T
  {
    try await Task { try await body() }.value
  }

  private func distinct(_ ids: [String]) -> [String] {
    var seen = Set<CodeUnitKey>()
    return ids.filter { seen.insert(CodeUnitKey($0)).inserted }
  }

  private func chunks(_ ids: [String]) -> [[String]] {
    stride(from: 0, to: ids.count, by: Self.idChunk).map {
      Array(ids[$0..<min($0 + Self.idChunk, ids.count)])
    }
  }

  /// `accountOf`, asked only of a chat that does not wait for a DID of this device.
  private func blobAccount(_ conversationId: String) async -> BlobAccount {
    do {
      if try await waitsForOwnDid(conversationId) { return .untold }
    } catch {
      return .untold
    }
    return await accountOf(conversationId)
  }

  /// The rows of `conversationId` with one of `messageIds`, read in chunks that stay under
  /// SQLite's limit on bound variables.
  private func rowsOf(_ conversationId: String, _ messageIds: [String]) async throws
    -> [MessageRecord]
  {
    var rows: [MessageRecord] = []
    for chunk in chunks(messageIds) {
      rows += try await messageStore.getMessagesByIds(
        conversationId: conversationId, messageIds: chunk)
    }
    return rows
  }

  /// What a transaction took away, for the work that follows its commit.
  private final class Gone {
    var files: [String] = []
    var blobIds: [String] = []
    var whistleBlobIds: [String: [String]] = [:]
    /// By the mailbox's DID.
    var mailboxBlobIds: [String: [String]] = [:]
    var packed: [String] = []
    var hadItems = false
    var releasedUnread = false
  }

  /// Erases `row` in place inside the caller's transaction and notes what it held in `gone`.
  ///
  /// The caller has dropped the row's queued copies, with those of the rest of its batch.
  ///
  /// - Returns: false when the row was erased before, which changes nothing.
  private func erase(_ row: MessageRecord, now: Int64, gone: Gone) async throws -> Bool {
    if !(try await MessageControlOps.eraseInPlace(
      messageStore: messageStore, row: row, now: now, purgingCopies: false))
    {
      return false
    }
    if MessageControlOps.isUnreadIncoming(row) { gone.releasedUnread = true }
    let items = try await attachmentStore.getAttachmentsForMessage(row.id)
    if !items.isEmpty { gone.hadItems = true }
    gone.files += items.flatMap(TransferStore.filesOf)
    let blobIds =
      isOurs(row) ? try await attachmentStore.getDeletableBlobIds(messageId: row.id) : []
    if !blobIds.isEmpty {
      if await isWhistleThread(row.conversationId) {
        gone.whistleBlobIds[row.conversationId, default: []] += blobIds
      } else {
        switch await blobAccount(row.conversationId) {
        case .main: gone.blobIds += blobIds
        case .mailbox(let did): gone.mailboxBlobIds[did, default: []] += blobIds
        case .untold: break
        }
      }
    }
    _ = try await attachmentStore.deletePreviewsForMessage(row.id)
    _ = try await attachmentStore.deleteForMessage(row.id)
    return true
  }

  /// Takes the chat notifications off the screen once no unread message is left to announce. They
  /// carry a fixed text and no message id, so one that still has unread messages behind it stays.
  private func dropStaleAlerts() async {
    do {
      if try await conversationStore.getUnreadTotal() == 0 { clearAlerts([.chat, .message]) }
    } catch {
      log.debug("Notifications not settled: \(errorTypeName(error))")
    }
  }

  /// What follows a commit: it runs to the end whatever happens to the caller.
  private func afterCommit(_ gone: Gone) async {
    if gone.releasedUnread { await dropStaleAlerts() }
    await deleteFiles(gone.files)
    if gone.hadItems { await clearDecrypted() }
    // Best effort: the copy of a text is in Navia's store only while Navia is open
    for id in gone.packed {
      do {
        try await removePacked(id)
      } catch {
        log.debug("A packed copy was not removed: \(errorTypeName(error))")
      }
    }
    await deleteBlobsOf(gone)
  }

  /// Asks the mediator to drop the blobs `gone` names, the main account's and each whistle thread's
  /// on its own lane, bounded: a blob left behind expires with the mediator's retention.
  private func deleteBlobsOf(_ gone: Gone) async {
    if gone.blobIds.isEmpty && gone.whistleBlobIds.isEmpty && gone.mailboxBlobIds.isEmpty {
      return
    }
    let blobIds = gone.blobIds
    let whistleBlobIds = gone.whistleBlobIds
    let mailboxBlobIds = gone.mailboxBlobIds
    _ = try? await withTimeoutOrNil(Self.blobDeleteTimeout, clock: ContinuousClock()) {
      [deleteBlobs, deleteWhistleBlobs, deleteMailboxBlobs] in
      if !blobIds.isEmpty { await deleteBlobs(blobIds) }
      for (conversationId, ids) in whistleBlobIds { await deleteWhistleBlobs(conversationId, ids) }
      for (did, ids) in mailboxBlobIds { await deleteMailboxBlobs(did, ids) }
    }
  }

  /// Queues the delete of `row` for `recipient`: a message is erased once, so no row of this key
  /// is in flight.
  private func queue(conversationId: String, row: MessageRecord, recipient: String, now: Int64)
    async throws
  {
    try await outboxStore.enqueue(
      MessageControlOutboxRecord(
        kind: ControlOutboxKind.delete.rawValue, conversationId: conversationId,
        targetSenderDid: row.wireSenderId, targetWireId: row.wireId, recipientDid: recipient,
        queuedAt: now))
  }

  /// Who is owed the delete of `row`. A direct chat has its peer. A group owes the recipients the
  /// message was sent to who are members now: a member who joined later never had it, and one who
  /// left keeps their copy. A message still `SENDING` has no recipient rows until its send claims
  /// them, so every current member is owed it.
  private func recipientsOf(_ conversation: Conversation, row: MessageRecord, ourDid: String)
    async throws -> [String]
  {
    switch conversation.type {
    case .group:
      let members = try await groupMemberStore.getOtherMemberDids(groupId: conversation.id)
        .filter { !KotlinText.equals($0, ourDid) }
      let sentTo = Set(
        try await messageStore.getRecipients(row.id).map { CodeUnitKey($0.recipientDid) })
      if sentTo.isEmpty && KotlinText.equals(row.status, MessageStatus.sending.rawValue) {
        return members
      }
      return members.filter { sentTo.contains(CodeUnitKey($0)) }
    default:
      return conversation.participants.filter { !$0.isCurrentUser }.map(\.userId)
        .filter { !KotlinText.equals($0, ourDid) }
    }
  }

  private func ourDidIn(_ conversation: Conversation) async throws -> String? {
    switch conversation.type {
    case .group: try await groupMemberStore.getOurGroupDid(groupId: conversation.id)
    default: conversation.participants.first(where: \.isCurrentUser)?.userId
    }
  }

  private func takesDeleteForEveryone(_ conversation: Conversation) -> Bool {
    (conversation.type == .direct || conversation.type == .group) && conversation.status == .active
  }

  /// A message of ours under our current DID in the chat: after a group rejoin an older row sits
  /// under the DID we had then, which the peers would refuse a delete from.
  private func isEligible(_ row: MessageRecord, ourDid: String) -> Bool {
    KotlinText.equals(row.wireSenderId, ourDid) && MessageControlOps.isTargetable(row)
  }

  /// Our own message has the id it travels under as its local id; a received one has a local id of
  /// its own.
  private func isOurs(_ row: MessageRecord) -> Bool { KotlinText.equals(row.wireId, row.id) }

  private func isStoppable(_ row: MessageRecord) -> Bool {
    Self.stoppableFrom.contains { KotlinText.equals($0, row.status) }
  }
}
