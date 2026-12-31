/// What `MessageDeletionRepository.applyDelete(conversationId:authorDid:wireIds:)` did with the ids
/// of one `message-delete` frame.
public struct RemoteDeleteResult: Sendable, Hashable {
  /// Messages of the author that were stored and are now erased.
  public var erased: Int
  /// Ids with no stored message: each now has a tombstone, so the message is not stored if it
  /// arrives later.
  public var tombstoned: Int

  public init(erased: Int, tombstoned: Int) {
    self.erased = erased
    self.tombstoned = tombstoned
  }
}

/// What `MessageDeletionRepository.deleteForMe(conversationId:messageIds:)` did.
public struct DeleteForMeResult: Sendable, Hashable {
  /// Messages that were removed from this device.
  public var removed: Int
  /// Messages that stay: a whistle source's item whose blob is still owed a delete on the
  /// mediator, as a clear keeps it.
  public var kept: Int

  public init(removed: Int, kept: Int) {
    self.removed = removed
    self.kept = kept
  }
}

/// What a conversation that is about to be deleted leaves outside its own rows: the blobs of our
/// own messages on the mediator, and whether a notification may still announce an unread message.
/// Read before the rows go (`MessageDeletionRepository.leftoversOf(conversationId:)`). Ids stay out
/// of the description.
public struct ConversationLeftovers: Sendable, Hashable, CustomStringConvertible {
  public var blobIds: [String]
  public var hadUnread: Bool
  /// The blobs are of an account of their own, a whistle thread's or a mailbox's: they are asked
  /// to be dropped on its link and never on the main socket, so before the chat goes.
  public var ownLane: Bool
  /// The DID of the chat's mailbox, when the blobs are a mailbox's. They can be asked once the
  /// chat's rows are gone, which a whistle's cannot.
  public var mailbox: String?

  public init(blobIds: [String], hadUnread: Bool, ownLane: Bool = false, mailbox: String? = nil) {
    self.blobIds = blobIds
    self.hadUnread = hadUnread
    self.ownLane = ownLane
    self.mailbox = mailbox
  }

  public var description: String {
    "ConversationLeftovers(blobs=\(blobIds.count), hadUnread=\(hadUnread))"
  }
}

/// Deleting messages (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"): what a
/// `message-delete` frame does here, and the two things the user can do to a message of a chat.
/// nyx-android's `MessageDeletionRepository`.
///
/// Nothing here promises the message is gone anywhere else. "For everyone" is a request that the
/// other apps of the chat may ignore, a copy may have been saved, and a member who left keeps
/// theirs.
public protocol MessageDeletionRepository: Sendable {
  /// Applies a `message-delete` frame whose proven sender is `authorDid`, resolved to
  /// `conversationId`, a direct or group conversation, for `wireIds` (the ids the author gave the
  /// messages). One transaction for the whole frame. A message stored under (author, id) in this
  /// conversation, not a system line and not deleted, is erased in place: it stays as an
  /// invisible marker no screen draws, its content, preview, quote, items and reactions go, and so do the parked ops and
  /// control-outbox rows that name it, and the quotes of it lose their snippet. An id that is not
  /// stored writes a tombstone. A message of another conversation, or one deleted already, changes
  /// nothing and writes no tombstone, so a replay is a no-op. After the commit the item files are
  /// deleted and the decrypted caches emptied.
  ///
  /// A database failure throws, so the inbound journal keeps the frame and runs it again.
  func applyDelete(conversationId: String, authorDid: String, wireIds: [String]) async throws
    -> RemoteDeleteResult

  /// Removes `messageIds` of `conversationId` from this device only: each row goes, with its
  /// items, files and reactions, the quotes of it lose their snippet, and a received message
  /// leaves a tombstone so a resend cannot bring it back. Nothing is sent, and the delete requests
  /// already owed to the peers for a message of ours stay owed. A message of ours still being sent
  /// is cancelled first. A system line is never removed here. A message with an item of a whistle
  /// source's whose blob is still owed a delete on the mediator stays, since its row carries that
  /// debt.
  func deleteForMe(conversationId: String, messageIds: [String]) async throws -> DeleteForMeResult

  /// Asks the other side of `conversationId` to remove `messageIds`, and erases them here in place
  /// (they stay as invisible markers). It is all or nothing: nothing happens, and 0 is
  /// returned, unless every id is a message of ours under our current DID in the chat, not a
  /// system line, not deleted, and the chat is an active direct or group conversation. In one
  /// transaction the rows are erased and one `DELETE` row per message and recipient joins the
  /// control outbox; after the commit the packed copy, the local files and, when connected, the
  /// uploaded blobs go. Sending is `ControlOutboxRepository.flush()`'s job.
  ///
  /// - Returns: how many messages were deleted.
  func deleteForEveryone(conversationId: String, messageIds: [String]) async throws -> Int

  /// Erases every message stored in `conversationId` under `authorDid`, as a `message-delete` frame
  /// naming all of them would: for a member of a group who left with `"erase": true`. The author's
  /// DID is dead after the leave, so the tombstones this writes cost nothing.
  func applyDeleteAllFrom(conversationId: String, authorDid: String) async throws
    -> RemoteDeleteResult

  /// What a conversation that is about to be deleted leaves outside its own rows. Read before the
  /// rows go.
  func leftoversOf(conversationId: String) async throws -> ConversationLeftovers

  /// Asks the mediator to drop `leftovers`' blobs, best effort and bounded: what stays expires with
  /// the mediator's retention. With `withdrawNotifications` a notification that announced an unread
  /// message of the deleted conversation is taken back. Called after the delete commits, except for
  /// a whistle thread, whose blobs go on its own lane and so before its link ends.
  func clearLeftovers(
    conversationId: String, leftovers: ConversationLeftovers, withdrawNotifications: Bool) async
}

extension MessageDeletionRepository {
  /// `clearLeftovers(conversationId:leftovers:withdrawNotifications:)` without taking
  /// notifications back.
  public func clearLeftovers(conversationId: String, leftovers: ConversationLeftovers) async {
    await clearLeftovers(
      conversationId: conversationId, leftovers: leftovers, withdrawNotifications: false)
  }
}
