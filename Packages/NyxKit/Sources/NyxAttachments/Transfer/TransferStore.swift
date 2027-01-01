import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence

/// The rows the sender's transfer layer reads and writes (`docs/protocols/attachments.md`, "On the
/// device"), in SQLCipher.
///
/// Built only after the session check: the transfer layer reaches it through a closure, as
/// Android's `dagger.Lazy`, so a job in a process with no session opens no database.
///
/// `update(_:from:preview:)` writes the whole row but keeps the columns other code moves by
/// compare-and-set (`peer_fetch_state`, `peer_delete_state`) as the row holds them in its
/// transaction, where Android writes them back as the writer last read them (`docs/parity.md`).
public final class TransferStore: BlobDeleteQueue, Sendable {
  /// What is left to do for the `SENDING` messages, from `unfinished()`. The note to self is
  /// counted apart (`notes`), and so are the scheduled messages (`scheduled`): they are prepared
  /// and kept on this device, and need no network.
  public struct UnfinishedWork: Sendable, Hashable {
    /// Some item of a message with a recipient still has to be prepared.
    public let preparing: Bool
    /// Some item is prepared and still to upload, or some message has every item uploaded and its
    /// descriptor still to send.
    public let uploadable: Bool
    /// Some item is still to prepare or upload; false while only descriptors are unsent.
    public let itemsLeft: Bool
    /// About how many bytes the uploads still to start or finish move.
    public let uploadBytes: Int64
    /// Some message with a recipient has work left: a job for it needs a network.
    public let sends: Bool
    /// Some message of the note to self has an item still to prepare or to keep.
    public let notes: Bool
    /// Some `SCHEDULED` message has an item still to prepare: it is prepared and kept, and needs no
    /// network.
    public let scheduled: Bool

    public init(
      preparing: Bool, uploadable: Bool, itemsLeft: Bool = true, uploadBytes: Int64,
      sends: Bool = true, notes: Bool = false, scheduled: Bool = false
    ) {
      self.preparing = preparing
      self.uploadable = uploadable
      self.itemsLeft = itemsLeft
      self.uploadBytes = uploadBytes
      self.sends = sends
      self.notes = notes
      self.scheduled = scheduled
    }
  }

  /// What `replace(messageId:sources:timestamp:)` stored: the new message, and the files the old
  /// one named that no row names any more.
  public struct Replacement: Sendable, Hashable {
    public let messageId: String
    /// For deleting after the commit.
    public let leftoverFiles: [String]

    public init(messageId: String, leftoverFiles: [String]) {
      self.messageId = messageId
      self.leftoverFiles = leftoverFiles
    }
  }

  private let attachmentStore: AttachmentStore
  private let messageStore: MessageStore
  private let mailboxStore: MailboxStore?
  private let deviceStore: DeviceStore?
  private let transaction: any DatabaseTransactionRunner
  private let clock: any NyxClock
  private let atMaximum: @Sendable () async -> Bool

  public init(
    attachmentStore: AttachmentStore, messageStore: MessageStore, mailboxStore: MailboxStore? = nil,
    deviceStore: DeviceStore?, transaction: any DatabaseTransactionRunner,
    clock: any NyxClock = SystemClock(), atMaximum: @escaping @Sendable () async -> Bool
  ) {
    self.atMaximum = atMaximum
    self.attachmentStore = attachmentStore
    self.messageStore = messageStore
    self.mailboxStore = mailboxStore
    self.deviceStore = deviceStore
    self.transaction = transaction
    self.clock = clock
  }

  /// The transfer queue of `lane`: the id of each `SENDING` message with an item to prepare,
  /// upload or send, oldest first; of the conversation `conversationId` alone when it is given.
  public func queue(lane: TransferLane = .main, conversationId: String? = nil) async throws
    -> [String]
  {
    var seen = Set<CodeUnitKey>()
    var queued: [String] = []
    for item in try await outgoingItems(in: conversationId)
    where seen.insert(CodeUnitKey(item.messageId)).inserted {
      if try await laneOf(item.messageId) == lane { queued.append(item.messageId) }
    }
    return queued
  }

  /// The conversations of `lane` with a message in `queue(lane:conversationId:)`.
  public func queuedConversations(lane: TransferLane) async throws -> Set<String> {
    var conversations = Set<String>()
    var seen = Set<CodeUnitKey>()
    for item in try await outgoingItems(in: nil)
    where seen.insert(CodeUnitKey(item.messageId)).inserted {
      if try await laneOf(item.messageId) == lane { conversations.insert(item.conversationId) }
    }
    return conversations
  }

  /// `unfinished(lane:)` of the main lane, which the platform's jobs run.
  public func unfinished() async throws -> UnfinishedWork? {
    try await unfinished(lane: .main)
  }

  /// The `SCHEDULED` messages with an item to prepare, oldest first. Only the preparation reads
  /// them: no upload, grant or descriptor is ever made for a `SCHEDULED` message, so nothing of it
  /// reaches the mediator or the blob store before its time.
  public func scheduledQueue() async throws -> [String] {
    var seen = Set<CodeUnitKey>()
    return try await attachmentStore.getItemsOfScheduledMessages(states: [
      TransferState.preparing.rawValue
    ]).map(\.messageId).filter { seen.insert(CodeUnitKey($0)).inserted }
  }

  /// `queue(lane:conversationId:)` of `lane` summed up, or nil when nothing is left. A scheduled
  /// message is a direct or group chat's, so the main lane counts it.
  public func unfinished(lane: TransferLane) async throws -> UnfinishedWork? {
    var all: [AttachmentRecord] = []
    var lanes: [CodeUnitKey: TransferLane] = [:]
    for item in try await outgoingItems(in: nil) {
      let key = CodeUnitKey(item.messageId)
      if lanes[key] == nil { lanes[key] = try await laneOf(item.messageId) }
      if lanes[key] == lane { all.append(item) }
    }
    var scheduled = false
    if lane == .main { scheduled = !(try await scheduledQueue().isEmpty) }
    if all.isEmpty && !scheduled { return nil }
    var noteMessages = Set<CodeUnitKey>()
    for messageId in Set(all.map { CodeUnitKey($0.messageId) }) {
      if try await staysLocal(messageId.text) {
        noteMessages.insert(messageId)
      }
    }
    let items = all.filter { !noteMessages.contains(CodeUnitKey($0.messageId)) }
    let pending = items.filter { !$0.isIn(.uploaded) }
    var messages: [CodeUnitKey: [AttachmentRecord]] = [:]
    for item in items { messages[CodeUnitKey(item.messageId), default: []].append(item) }
    let toSend = messages.values.contains { message in message.allSatisfy { $0.isIn(.uploaded) } }
    var uploadBytes: Int64 = 0
    for item in pending {
      let size = try NyxBlob.ciphertextSize(paddedSize: Self.paddedSizeOf(item))
      uploadBytes += max(size - item.transferredBytes, 0)
    }
    return UnfinishedWork(
      preparing: pending.contains { $0.isIn(.preparing) },
      uploadable: toSend || pending.contains { !$0.isIn(.preparing) },
      itemsLeft: !pending.isEmpty,
      uploadBytes: uploadBytes, sends: !items.isEmpty, notes: !noteMessages.isEmpty,
      scheduled: scheduled)
  }

  /// The items of the `SENDING` messages that are still to prepare, upload or send, of the
  /// conversation `conversationId` alone when it is given.
  private func outgoingItems(in conversationId: String?) async throws -> [AttachmentRecord] {
    let items = try await attachmentStore.getItemsOfSendingMessages(states: Self.outgoingStates)
    guard let conversationId else { return items }
    return items.filter { KotlinText.equals($0.conversationId, conversationId) }
  }

  /// The lane `messageId` is in: its conversation's.
  public func laneOf(_ messageId: String) async throws -> TransferLane {
    var mailbox = false
    if let message = try await messageStore.getMessageById(messageId) {
      mailbox = try await mailboxStore?.runsOnMailbox(conversation: message.conversationId) ?? false
      if !mailbox { mailbox = try await waitsForOwnDid(conversation: message.conversationId) }
    }
    return TransferLane.of(try await conversationTypeOf(messageId), mailbox: mailbox)
  }

  /// Whether `conversationId` is a chat of this linked device that has no DID of its own there yet,
  /// at Maximum. The account moves no file of such a chat, since each one would tie the account to
  /// a chat on a mailbox: it is kept with the mailbox chats, where it asks for nothing and waits
  /// for its own DID. Below Maximum, and on the main device, no chat waits.
  public func waitsForOwnDid(conversation conversationId: String) async throws -> Bool {
    guard await atMaximum(), let deviceStore else { return false }
    return try await deviceStore.chatWithoutDevice(conversation: conversationId) != nil
  }

  /// The blobs of `messageId` the account its chat runs on may ask the mediator to delete
  /// (`AttachmentStore.deletableBlob`).
  public func deletableBlobIds(_ messageId: String) async throws -> [String] {
    try await attachmentStore.getDeletableBlobIds(messageId: messageId)
  }

  public func message(_ messageId: String) async throws -> MessageRecord? {
    try await messageStore.getMessageById(messageId)
  }

  /// The kind of conversation `messageId` is in, or nil when the message or its conversation is
  /// gone, or the kind is unknown.
  public func conversationTypeOf(_ messageId: String) async throws -> ConversationType? {
    guard let type = try await messageStore.getConversationTypeOfMessage(messageId) else {
      return nil
    }
    return ConversationType.allCases.first { KotlinText.equals($0.rawValue, type) }
  }

  /// The items whose blob is still to delete on the mediator once a whistle gateway fetched it
  /// (`peer_delete_state` `PENDING`), oldest message first.
  public func pendingBlobDeletes() async throws -> [AttachmentRecord] {
    try await attachmentStore.pendingBlobDeletes()
  }

  /// Records that `itemId`'s blob needs no more deleting, by compare-and-set from `PENDING`; true
  /// when it moved.
  public func blobDeleteDone(itemId: String) async throws -> Bool {
    try await attachmentStore.blobDeleteDone(itemId: itemId)
  }

  public func items(_ messageId: String) async throws -> [AttachmentRecord] {
    try await attachmentStore.getAttachmentsForMessage(messageId)
  }

  public func item(_ itemId: String) async throws -> AttachmentRecord? {
    try await attachmentStore.getAttachment(itemId)
  }

  /// Whether `messageId`, one of ours, holds an object the account was granted, in a chat this
  /// linked device has on a mailbox: queued before that chat's blobs went by the mailbox. The
  /// mailbox names neither its target nor its blob.
  public func holdsAccountBlobs(_ messageId: String) async throws -> Bool {
    try await !accountBlobs(messageId).isEmpty
  }

  /// Takes each such item back to `PREPARING` from this device's own copy, to be encrypted under a
  /// fresh key and uploaded by the mailbox, and leaves the old object to expire.
  ///
  /// - Returns: true when one moved.
  public func encryptAccountBlobsAgain(_ messageId: String) async throws -> Bool {
    let theirs = try await accountBlobs(messageId)
    if theirs.isEmpty { return false }
    return try await transaction {
      var moved = false
      for item in theirs {
        var again = item
        again.transferState = TransferState.preparing.rawValue
        again.sourceUri = item.localFile
        again.localFile = nil
        again.digest = nil
        again.blobId = nil
        again.uploadUrl = nil
        again.uploadedAt = nil
        again.transferredBytes = 0
        if try await self.write(again, from: item.transferState, preview: nil) { moved = true }
      }
      return moved
    }
  }

  /// The items `holdsAccountBlobs(_:)` is about; none on the main device.
  private func accountBlobs(_ messageId: String) async throws -> [AttachmentRecord] {
    guard let mailboxStore, let deviceStore,
      try await deviceStore.ownDevices().contains(where: \.main)
    else { return [] }
    let granted = try await attachmentStore.getAttachmentsForMessage(messageId).filter {
      $0.blobId != nil && !UploadSession.byMailbox($0.uploadUrl)
    }
    guard let conversationId = granted.first?.conversationId,
      try await mailboxStore.runsOnMailbox(conversation: conversationId)
    else { return [] }
    return granted
  }

  /// Writes `item` as it now is, by compare-and-set: only while its row is still in the state
  /// `from`, the one its writer last stored or read, and its message is still `SENDING`. So a
  /// preparer or an uploader that is late never brings back an item that a permanent failure, a
  /// cancel or a delete moved meanwhile. The row's `peer_fetch_state`,
  /// `peer_delete_state`, `conversation_id` and `message_timestamp` stay as the row holds them: a
  /// fold of a leftover conversation refiles the last two with the message.
  ///
  /// `preview`, an image's thumbnail, is stored with the row in the same transaction.
  ///
  /// - Returns: false, writing nothing, when the row is gone or no longer the writer's.
  public func update(
    _ item: AttachmentRecord, from: String, preview: AttachmentPreviewRecord? = nil
  ) async throws -> Bool {
    try await transaction { try await self.write(item, from: from, preview: preview) }
  }

  /// `update(_:from:preview:)` inside a transaction of the caller's.
  private func write(
    _ item: AttachmentRecord, from: String, preview: AttachmentPreviewRecord?
  ) async throws -> Bool {
    guard let row = try await attachmentStore.getAttachment(item.id) else { return false }
    let status = try await messageStore.getMessageById(row.messageId)?.status
    guard KotlinText.equals(row.transferState, from),
      let status, Self.writableMessageStates.contains(where: { KotlinText.equals($0, status) })
    else { return false }
    var write = item
    write.peerFetchState = row.peerFetchState
    write.peerDeleteState = row.peerDeleteState
    write.conversationId = row.conversationId
    write.messageTimestamp = row.messageTimestamp
    if try await attachmentStore.updateAttachment(write) == 0 { return false }
    if let preview { try await attachmentStore.insertPreview(preview) }
    return true
  }

  /// The other `PREPARING` items that are to read the picked source of `item`, of the same kind and
  /// in chats with people: one share sent to several chats. A copy of `item`'s ciphertext stands in
  /// for the source in each (`encrypted(_:preview:source:copies:)`). None for a whistle thread's
  /// item, on either side: it is prepared to a geometry of its own. `item`'s own message may be
  /// gone by now, deleted while it was prepared: the others still take their copy.
  public func sameSource(as item: AttachmentRecord) async throws -> [String] {
    guard let source = Self.pickedSourceOf(item),
      try await conversationTypeOf(item.messageId) != .whistle
    else { return [] }
    var others: [String] = []
    for other in try await attachmentStore.getPreparingFrom(source, kind: item.kind)
    where !KotlinText.equals(other.id, item.id) {
      if let type = try await conversationTypeOf(other.messageId), type != .whistle {
        others.append(other.id)
      }
    }
    return others
  }

  /// `item` as its preparation left it, stored as `update(_:from:preview:)` does from `PREPARING`,
  /// and in the same transaction each of `copies`, a copy of its file by the id of an item
  /// `sameSource(as:)` named, takes the place of `source` in that item: the copy's name, `item`'s
  /// key and padded size, which read it, what the preparation found of the content, and `preview`.
  /// The copies are given whether or not `item` itself is still wanted, so a message cancelled or
  /// deleted while it was prepared takes nothing from the others.
  ///
  /// - Returns: whether `item` itself moved, and the copies no item took.
  public func encrypted(
    _ item: AttachmentRecord, preview: AttachmentPreviewRecord?, source: String?,
    copies: [String: String]
  ) async throws -> (stored: Bool, unused: [String]) {
    try await transaction {
      let stored = try await self.write(
        item, from: TransferState.preparing.rawValue, preview: preview)
      var unused: [String] = []
      for (itemId, copy) in copies {
        guard var row = try await self.attachmentStore.getAttachment(itemId),
          row.sourceUri == source
        else {
          unused.append(copy)
          continue
        }
        row.mediaType = item.mediaType
        row.size = item.size
        row.paddedSize = item.paddedSize
        row.width = item.width
        row.height = item.height
        row.durationMs = item.durationMs
        row.blobKey = item.blobKey
        row.sourceUri = copy
        var theirs = preview
        theirs?.attachmentId = itemId
        if try await !self.write(row, from: TransferState.preparing.rawValue, preview: theirs) {
          unused.append(copy)
        }
      }
      return (stored, unused)
    }
  }

  /// Whether an item is still to be read from the picked source `uri`, so its copy has to stay.
  public func isSourceNamed(_ uri: String) async throws -> Bool {
    try await attachmentStore.isSourceNamed(uri)
  }

  /// A permanent failure: the message moves `SENDING → FAILED` by
  /// compare-and-set, and then its items still on their way move to `FAILED`, in one transaction.
  /// A scheduled message, whose preparation failed, moves `SCHEDULED → FAILED` the same way, with a
  /// time no later than now and the schedule it had, which keeps the outbox from sending it ahead
  /// of its time (`MessageStore.failScheduled(messageId:now:)`). A message a receipt, a cancel or
  /// another failure moved first is left as it is.
  ///
  /// - Returns: whether the message moved.
  public func failMessage(_ messageId: String) async throws -> Bool {
    let attachmentStore = attachmentStore
    let messageStore = messageStore
    let now = clock.currentTimeMillis
    return try await transaction {
      var moved =
        try await messageStore.transitionStatus(
          messageId: messageId, from: [MessageStatus.sending.rawValue],
          to: MessageStatus.failed.rawValue) > 0
      if !moved {
        moved = try await messageStore.failScheduled(messageId: messageId, now: now) > 0
      }
      if moved {
        _ = try await attachmentStore.transitionItems(
          messageId: messageId, from: Self.inTransferStates, to: TransferState.failed.rawValue)
      }
      return moved
    }
  }

  /// Whether `messageId` is a note that stays on this device: the account has no other device to
  /// tell, or it runs at Maximum, where a note's blob would go by the main account's lane and
  /// let the mediator tie the account's devices together. Otherwise a note's items are uploaded as
  /// a chat's are and the descriptor goes to the other devices through `sync`.
  public func staysLocal(_ messageId: String) async throws -> Bool {
    guard try await conversationTypeOf(messageId) == .noteToSelf else { return false }
    if await atMaximum() { return true }
    return try await deviceStore?.ownDevices().isEmpty ?? true
  }

  /// Keeps `messageId`, a message of the note to self, as it is on this device
  /// (`docs/protocols/attachments.md`, "On the device"): once every item is `ENCRYPTED`, its own
  /// file written, the items move `ENCRYPTED → AVAILABLE` and the message `SENDING → SENT`, in one
  /// transaction, by compare-and-set. Nothing is uploaded: the items never get a blob id, a grant
  /// or an upload target, and no descriptor is built.
  ///
  /// Refuses any message that is not in the note to self, so a message that has a recipient can
  /// never be settled without being sent.
  ///
  /// - Returns: whether the message moved; false, writing nothing, for another kind of message, an
  ///   item still to prepare, or a message another writer moved first.
  public func keepLocal(_ messageId: String) async throws -> Bool {
    // A conversation keeps its type for life, so it is read before the transaction opens
    guard try await staysLocal(messageId) else { return false }
    let attachmentStore = attachmentStore
    let messageStore = messageStore
    return try await transaction {
      let items = try await attachmentStore.getAttachmentsForMessage(messageId)
      if items.isEmpty || items.contains(where: { !$0.isIn(.encrypted) }) { return false }
      let moved =
        try await messageStore.transitionStatus(
          messageId: messageId, from: [MessageStatus.sending.rawValue],
          to: MessageStatus.sent.rawValue) > 0
      if moved {
        _ = try await attachmentStore.transitionItems(
          messageId: messageId, from: [TransferState.encrypted.rawValue],
          to: TransferState.available.rawValue)
      }
      return moved
    }
  }

  /// Takes back the `FAILED` items of `messageId`, a message a resend just claimed from `FAILED`,
  /// to the first step each still needs (the attachments protocol; `firstIncompleteStep(_:)`).
  ///
  /// - Returns: the items as they now are, or an empty list when the message has none.
  public func resumeItems(_ messageId: String) async throws -> [AttachmentRecord] {
    let attachmentStore = attachmentStore
    return try await transaction {
      var items: [AttachmentRecord] = []
      for item in try await attachmentStore.getAttachmentsForMessage(messageId) {
        guard item.isIn(.failed) else {
          items.append(item)
          continue
        }
        var resumed = item
        resumed.transferState = Self.firstIncompleteStep(item).rawValue
        _ = try await attachmentStore.updateAttachment(resumed)
        items.append(resumed)
      }
      return items
    }
  }

  /// Deletes `messageId` with its items and previews (the foreign keys cascade).
  ///
  /// - Returns: the file names its items referenced (`filesOf(_:)`), for deleting after the
  ///   commit.
  public func delete(_ messageId: String) async throws -> [String] {
    let attachmentStore = attachmentStore
    let messageStore = messageStore
    return try await transaction {
      let files = try await attachmentStore.getAttachmentsForMessage(messageId).flatMap(
        Self.filesOf)
      if let message = try await messageStore.getMessageById(messageId) {
        try await messageStore.deleteMessage(message)
      }
      return files
    }
  }

  /// Shows `messageId`, a `FAILED` message past its replay window, as expired before sending
  ///: its items move to `TransferState.expiredBeforeSending`, in one transaction, only
  /// while the message is still `FAILED`.
  ///
  /// - Returns: whether an item moved.
  public func markExpired(_ messageId: String) async throws -> Bool {
    let attachmentStore = attachmentStore
    let messageStore = messageStore
    return try await transaction {
      guard let status = try await messageStore.getMessageById(messageId)?.status,
        KotlinText.equals(status, MessageStatus.failed.rawValue)
      else { return false }
      return try await attachmentStore.transitionItems(
        messageId: messageId, from: Self.replayableStates,
        to: TransferState.expiredBeforeSending.rawValue) > 0
    }
  }

  /// `markExpired(_:)` for every `FAILED` message with a blob uploaded at or before
  /// `uploadedBefore` by the local clock. Received items and the messages still sending are left
  /// alone.
  ///
  /// - Returns: how many messages it marked.
  public func markExpiredUploadedBefore(_ uploadedBefore: Int64) async throws -> Int {
    var marked = 0
    for messageId in try await attachmentStore.getFailedMessagesUploadedBefore(
      uploadedBefore: uploadedBefore, states: Self.replayableStates)
    where try await markExpired(messageId) {
      marked += 1
    }
    return marked
  }

  /// A resend claimed `messageId` back to `SENDING`, and a blob of it is past its replay window
  ///: the message moves `SENDING → FAILED` by compare-and-set, and its items to
  /// `TransferState.expiredBeforeSending`, in one transaction.
  ///
  /// - Returns: whether the message moved.
  public func failExpired(_ messageId: String) async throws -> Bool {
    let attachmentStore = attachmentStore
    let messageStore = messageStore
    return try await transaction {
      let moved =
        try await messageStore.transitionStatus(
          messageId: messageId, from: [MessageStatus.sending.rawValue],
          to: MessageStatus.failed.rawValue) > 0
      if moved {
        _ = try await attachmentStore.transitionItems(
          messageId: messageId, from: Self.replayableStates,
          to: TransferState.expiredBeforeSending.rawValue)
      }
      return moved
    }
  }

  /// Puts a new message in place of `messageId`, a `FAILED` message past its replay window
  ///, in one transaction and only while it is still `FAILED`: the new
  /// message has a new id, the local clock's `timestamp` and `SENDING`; for each item of `sources`
  /// (an item of the old message and what its new item is prepared from) a new item with a new
  /// id, its kind, type, name, size and preview, `PREPARING` from that source, and nothing of the
  /// old upload or digest. An item prepared from this device's own copy
  /// (`AttachmentFileStore.isLocalFileName(_:)`) keeps the copy's key and padded size, which read
  /// it, until it is encrypted under a fresh key. The old message then goes, with its rows, so a
  /// second resend of it finds nothing to send.
  ///
  /// - Returns: the new message, or nil, storing nothing, when `messageId` is gone or no longer
  ///   `FAILED`.
  public func replace(
    messageId: String, sources: [(item: AttachmentRecord, source: String)], timestamp: Int64
  ) async throws -> Replacement? {
    let attachmentStore = attachmentStore
    let messageStore = messageStore
    return try await transaction {
      guard let original = try await messageStore.getMessageById(messageId),
        KotlinText.equals(original.status, MessageStatus.failed.rawValue)
      else { return nil }
      let replacementId = UUID().uuidString.lowercased()
      var replacement = original
      replacement.id = replacementId
      // The wire id moves with the id: the copy would keep the old one, which the old row still
      // holds under the same sender, and the replacement goes out under its own.
      replacement.wireId = replacementId
      replacement.timestamp = timestamp
      replacement.status = MessageStatus.sending.rawValue
      try await messageStore.insertMessage(replacement)
      let copies = sources.map { item, source in
        let ownCopy = AttachmentFileStore.isLocalFileName(source)
        return AttachmentRecord(
          id: UUID().uuidString.lowercased(),
          messageId: replacementId,
          conversationId: original.conversationId,
          messageTimestamp: timestamp,
          itemIndex: item.itemIndex,
          kind: item.kind,
          mediaType: item.mediaType,
          filename: item.filename,
          size: item.size,
          paddedSize: ownCopy ? item.paddedSize : 0,
          width: item.width,
          height: item.height,
          durationMs: item.durationMs,
          blobKey: ownCopy ? item.blobKey : nil,
          sourceUri: source,
          transferState: TransferState.preparing.rawValue)
      }
      try await attachmentStore.insertAttachments(copies)
      for (old, copy) in zip(sources, copies) {
        if var preview = try await attachmentStore.getPreview(old.item.id) {
          preview.attachmentId = copy.id
          try await attachmentStore.insertPreview(preview)
        }
      }
      try await messageStore.deleteMessage(original)
      return Replacement(
        messageId: replacementId,
        leftoverFiles: sources.flatMap { item, source in
          // Kotlin's `filesOf(item) - source`: without the first occurrence of the source only.
          var files = Self.filesOf(item)
          if let first = files.firstIndex(where: { KotlinText.equals($0, source) }) {
            files.remove(at: first)
          }
          return files
        })
    }
  }

  /// An item that is not prepared yet has no padded size; its source's size stands in.
  private static func paddedSizeOf(_ item: AttachmentRecord) throws -> Int64 {
    if item.paddedSize > 0 { return item.paddedSize }
    return min(try BlobBuckets.pad(item.size), NyxBlob.maxPaddedSize)
  }

  /// The step a `FAILED` item of a resend goes back to, from what its row holds: an upload that
  /// finished goes back to `UPLOADED`, one with a session to `UPLOADING`, a complete ciphertext to
  /// `ENCRYPTED`, and anything else to `PREPARING`. An item still to encrypt again from this
  /// device's own copy (`replace(messageId:sources:timestamp:)`) holds the copy's key but no
  /// digest, so it goes back to `PREPARING`, and the old ciphertext never goes out under the old
  /// key.
  public static func firstIncompleteStep(_ item: AttachmentRecord) -> TransferState {
    if item.blobId != nil && item.uploadedAt != nil { return .uploaded }
    if item.blobId != nil && item.uploadUrl != nil { return .uploading }
    if item.localFile != nil && item.blobKey != nil && item.digest != nil { return .encrypted }
    return .preparing
  }

  /// The files under `attachments/` `item` names: its own, and the copy it is encrypted again
  /// from until it is encrypted (`AttachmentFileStore.isLocalFileName(_:)`).
  public static func filesOf(_ item: AttachmentRecord) -> [String] {
    [item.localFile, item.sourceUri.flatMap { AttachmentFileStore.isLocalFileName($0) ? $0 : nil }]
      .compactMap { $0 }
  }

  /// The picked source `item` is still to be encrypted from, a URI rather than this device's own
  /// copy (`filesOf(_:)`); nil once it is encrypted, which clears the source.
  public static func pickedSourceOf(_ item: AttachmentRecord) -> String? {
    item.sourceUri.flatMap { AttachmentFileStore.isLocalFileName($0) ? nil : $0 }
  }

  /// The states of a `FAILED` message's items that a replay can still take: what
  /// `markExpired(_:)` moves.
  private static let replayableStates = [
    TransferState.failed.rawValue, TransferState.uploaded.rawValue,
  ]

  /// The states of an item on its way out, done or not.
  public static let outgoingStates = [
    TransferState.preparing.rawValue,
    TransferState.encrypted.rawValue,
    TransferState.uploading.rawValue,
    TransferState.uploaded.rawValue,
  ]

  /// The statuses a message may have while its items are prepared: sending now, or scheduled for
  /// later.
  private static let writableMessageStates = [
    MessageStatus.sending.rawValue, MessageStatus.scheduled.rawValue,
  ]

  /// The states the transfer layer still owns: `failStaleSendingMessages` leaves these alone.
  public static let inTransferStates = [
    TransferState.preparing.rawValue,
    TransferState.encrypted.rawValue,
    TransferState.uploading.rawValue,
  ]
}

extension AttachmentRecord {
  /// Whether the row's `transfer_state` is `state`'s Kotlin name, code unit for code unit, as
  /// Kotlin's `transferState == state.name` compares.
  func isIn(_ state: TransferState) -> Bool {
    KotlinText.equals(transferState, state.rawValue)
  }

  /// Whether the row's `transfer_state` is one of `states`, code unit for code unit.
  func isIn(_ states: [TransferState]) -> Bool {
    states.contains { isIn($0) }
  }

  /// The row's `transfer_state` as a `TransferState`, or nil for a name this build does not know.
  var storedTransferState: TransferState? {
    TransferState.allCases.first { KotlinText.equals($0.rawValue, transferState) }
  }
}
