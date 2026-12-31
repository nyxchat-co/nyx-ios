public import NyxProtocol

/// What `MessageRepository.saveIncomingMessage` did.
public struct IncomingSave: Sendable, Equatable {
  /// The message was stored now; false for a replay, with nothing written.
  public var stored: Bool

  public init(stored: Bool) {
    self.stored = stored
  }

  public static let replayed = IncomingSave(stored: false)
}

/// The messages and conversations of this device.
public protocol MessageRepository: Sendable {
  /// Every conversation of the current user that is not hidden, pinned ones first and then the
  /// most recent first. Every list, search and share target reads this one.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getConversations() -> AsyncThrowingStream<[Conversation], any Error>

  /// The same stream with the hidden conversations in it. Only the readers that must still find a
  /// hidden conversation use it: the chat screen, and the whistle close at a transfer.
  ///
  /// Cold, as `getConversations()`.
  func getConversationsIncludingHidden() -> AsyncThrowingStream<[Conversation], any Error>

  /// The hidden conversations of any type, pinned ones first and then the most recent first.
  ///
  /// Cold, as `getConversations()`.
  func getHiddenConversations() -> AsyncThrowingStream<[Conversation], any Error>

  /// The newest messages of `conversationId`, as many as `limit` allows, oldest first.
  ///
  /// One window per limit: the caller reads a new stream when it wants a larger one, which loads
  /// older messages (Android takes the limit as a `Flow` and restarts the query with each value).
  /// The stream yields again on every change inside the window, attachment progress included, and
  /// skips a window equal to the one before it.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getMessageWindow(conversationId: String, limit: Int) -> AsyncThrowingStream<
    MessageWindow, any Error
  >

  /// The message of `conversationId` that holds the attachment item `attachmentId`, whatever its
  /// age; nil when there is none.
  ///
  /// Cold, as `getMessageWindow(conversationId:limit:)`.
  func getMessageHoldingAttachment(conversationId: String, attachmentId: String)
    -> AsyncThrowingStream<Message?, any Error>

  /// How many messages of `conversationId` are newer than `messageId`, or nil when the
  /// conversation holds no such message (deleted since it was quoted).
  func positionOf(conversationId: String, messageId: String) async throws -> Int?

  /// The oldest message of `conversationId` from someone else that is not read, with how many
  /// there are, system notices, deleted and expired messages left out; nil when all are read.
  func getUnreadAnchor(conversationId: String, currentUserId: String) async throws
    -> UnreadAnchor?

  /// Which of the messages `refs` name are in `conversationId`, wherever they sit in its history,
  /// each with its local id. A quote names its original by sender and wire id, since two senders
  /// may hold the same wire id, and one older than the chat's window is told from a deleted one by
  /// this; a `MessageRef` with no match is absent from the result.
  func resolveQuoted(conversationId: String, refs: Set<MessageRef>) async throws
    -> [MessageRef: String]

  /// One page of the text a search can match, oldest first, starting after the message at
  /// (`afterTimestamp`, `afterId`): id, content and timestamp, with no attachment items. System
  /// notices are left out. A keyset page, so a long history is scanned in bounded steps.
  func getSearchablePage(conversationId: String, afterTimestamp: Int64, afterId: String, limit: Int)
    async throws -> [SearchableMessage]

  /// The message with the local id `messageId` (`Message.id`), if there is one. Never with an id
  /// read from a frame: that is `findMessage(senderDid:wireId:)`.
  func getMessage(messageId: String) async throws -> Message?

  /// The message that travelled under `senderDid` with the DIDComm id `wireId`
  /// (`Message.wireSenderId`), or nil when there is none. The way every id read from a frame is
  /// resolved: `senderDid` is the proven `from` for a peer's message, and our DID in the
  /// conversation for a message of ours that a receipt names.
  func findMessage(senderDid: String, wireId: String) async throws -> Message?

  /// Sends a new message.
  ///
  /// A message of the note to self is stored `sent` and goes no further: nothing is packed, no
  /// socket is touched and no outbox row is written.
  func sendMessage(_ message: Message) async throws -> Message

  /// Stores every one of `messages` in one transaction, as a send stores one, so that no kill of
  /// the app can keep some and lose the others. Nothing is sent: `sendStored(messageId:)` does
  /// that. One left unsent is failed by the stale sweep and resent from there.
  ///
  /// - Returns: The messages as stored.
  func storeForSending(_ messages: [Message]) async throws -> [Message]

  /// Sends a message that `storeForSending(_:)` wrote. A failure settles its status as after
  /// `sendMessage(_:)`.
  ///
  /// - Returns: nil, doing nothing, when the message is no longer `sending` or is being sent.
  @discardableResult
  func sendStored(messageId: String) async throws -> Message?

  /// Persists a message that arrived from a peer and surfaces it in its conversation.
  ///
  /// Three writes, in this order and in one transaction: the message row, the conversation
  /// timestamp (set to `Message.timestamp`), and the unread count, incremented in one UPDATE so a
  /// concurrent reset from the chat screen cannot be overwritten by a read-then-write. The inbound
  /// journal replays a frame whose first run died part way, and a replay that finds the row takes
  /// the message as handled, so the row is never there without the bump that goes with it.
  ///
  /// The row is inserted, never upserted, in the one transaction that finds out whether the
  /// message is stored already: a message with the same sender and `Message.wireId` is a replay,
  /// and the timestamp and unread bump would otherwise resurface a conversation the user already
  /// read. The caller builds the row with a local `Message.id` of its own and the frame's id as
  /// `Message.wireId`.
  ///
  /// - Returns: `IncomingSave.stored` when the message was stored, false, with nothing written, when
  ///   its sender's message with that wire id was already stored.
  @discardableResult
  func saveIncomingMessage(_ message: Message) async throws -> IncomingSave

  /// `saveIncomingMessage(_:)` for a message whose body carried `timer`: the sender's view of the
  /// chat's setting, which is adopted in the same transaction when it supersedes ours, with its
  /// system line drawn just before the message. What waited for the message (the reactions and
  /// edits that arrived before it) is applied in that transaction too.
  ///
  /// - Returns: as `saveIncomingMessage(_:)`.
  @discardableResult
  func saveIncomingMessage(_ message: Message, timer: ChatTimer) async throws -> IncomingSave

  /// Whether a message from `senderDid` with the wire id `wireId` was deleted or expired here and
  /// its tombstone still gates, so it is never stored again.
  func isTombstoned(senderDid: String, wireId: String) async throws -> Bool

  /// Re-sends a message that is already stored locally, keeping its id and timestamp.
  ///
  /// The message goes back to `sending` and settles exactly as a first send would: `sent` or
  /// `failed`, or `delivered` when the recipient's receipt arrives before the send path settles
  /// (see `markDelivered`). Reusing the id matters: the recipient files a message under the id in
  /// the envelope, so a resend with a fresh id would arrive as a duplicate conversation entry.
  ///
  /// Only a `failed` message is replayed. The move back to `sending` is a compare-and-set from
  /// `failed`, so a message in any other status comes back exactly as stored and nothing is sent.
  /// That includes a direct or whistle message whose receipt claimed the row first: it comes back
  /// `delivered` and stays off the wire (see `markDelivered`).
  ///
  /// The one exception to the id is an attachment message whose uploaded blob is past its replay
  /// window (`docs/protocols/attachments.md`, "Lifetimes"): a new message, with a new id, new
  /// items, a new upload and a new key, takes its place and is returned, and the old message is
  /// gone, so a second call for it finds nothing and sends nothing.
  ///
  /// - Returns: the message with its new status (or its stored status when it was not `failed`),
  ///   the new message in its place past its replay window, or nil when no message with that id
  ///   exists.
  ///
  /// A replay carries the time the message was written, and the receiver files it there; the
  /// user's Retry (`byUser`) does not, so a message retried days later lands where it is seen.
  func resendMessage(messageId: String, byUser: Bool) async throws -> Message?

  /// Sends the messages a whistle queued while it was `pending`, now that its accept has bound the
  /// thread DID (`docs/protocols/whistles.md`, "Handshake messages"): the conversation's own
  /// messages in `sending` or `failed`, oldest first, each one the way `resendMessage(messageId:)`
  /// sends it, so the first message (stored `sending` when the whistle opened) goes out before
  /// anything typed afterwards.
  ///
  /// A row another attempt is already sending is skipped, and a conversation that is not an active
  /// whistle sends nothing. A link that comes up later asks for `sending` rows only
  /// (`includeFailed` false): a `failed` row was refused, or its send was given up, and it is the
  /// user's to send again, not the link's to send on every poll.
  func flushWhistleQueue(conversationId: String, includeFailed: Bool) async throws

  /// Sends the messages a group held `sending` while none of its invitees had joined, oldest
  /// first, now that one has: each the way `resendMessage(messageId:)` sends it, to the members it
  /// was written for. Never throws.
  func flushGroupQueue(groupId: String) async

  /// Sends what waited for the Olm session between `ourDid` and `peerDid`, now that it exists
  /// (navia's `docs/protocol.md`): the direct and whistle messages of the pair still in
  /// `sending` or `failed`, oldest first, and the group copies in `AWAITING_SESSION`, each one the
  /// way a resend sends it. A row another attempt is already sending is skipped.
  func flushAwaitingSession(ourDid: String, peerDid: String) async throws

  /// Sends `peerDid` again the messages it may have lost with its sessions: our own messages
  /// of the pair that were `sent`, and with `haveUntil` (a restored peer says what it still holds)
  /// `delivered` or `read` ones newer than it, at most 30 days old and at most 500, under their
  /// own ids and without touching their status; the receiver drops a duplicate. An attachment
  /// message goes as its descriptor while every blob is inside its replay window, and is left for
  /// the user to send again once one is not.
  ///
  /// Throws once every row was tried when the mediator did not take all of them, so the caller
  /// keeps the resend owed.
  func resendUndelivered(ourDid: String, peerDid: String, haveUntil: Int64?) async throws

  /// The pairs (our DID, peer DID) that have a message waiting for a session: a group copy in
  /// `AWAITING_SESSION`, or a direct or whistle message in `sending` whose sender is us. The
  /// sweep at each connect serves the ones that have a session by now.
  func pairsAwaitingSession() async throws -> [RatchetPair]

  /// Re-sends a group message that reached somebody, `sent` or `delivered`, to its recipients
  /// whose copy failed and who are members of the group now (`docs/protocols/groups.md`,
  /// "Reliability"), keeping its id.
  ///
  /// The message's own status never moves back: it stays `sent` or `delivered`, and only those
  /// recipients' copies go out again. A recipient who left the group since is not sent it, and a
  /// recipient who already holds it drops the duplicate by its id. A message sent before
  /// per-recipient delivery was tracked has no failed recipients on record and sends nothing.
  ///
  /// - Returns: true when every such recipient's copy was handed to the socket, false when one is
  ///   still owed, nil when there was nothing to resend: no such message, not a group message in
  ///   `sent` or `delivered`, a closed conversation, or no failed recipient who is still a member.
  ///
  /// `byUser` as in `resendMessage(messageId:byUser:)`.
  func resendToFailedRecipients(messageId: String, byUser: Bool) async throws -> Bool?

  /// Every message the outbox owes a send, oldest first: each one still sitting in `failed`, and
  /// each group message that is `sent` or `delivered` with a failed recipient who is still a
  /// member (`resendToFailedRecipients`).
  ///
  /// Oldest first because the outbox replays in the order the user wrote the messages.
  func getFailedMessages() async throws -> [Message]

  /// Settles messages stuck in `sending` since before `olderThan`, in milliseconds since 1970,
  /// marking them `failed` so the outbox can pick them up.
  ///
  /// Nothing else reconciles them: a send that dies between writing `sending` and settling
  /// (process death, a cancelled task) leaves a row no code path will ever revisit.
  ///
  /// A row held for a connection (`heldOfflineMessages()`) is not stranded: it is left to its
  /// replay, so a message written offline never reads `failed`.
  ///
  /// Only the rows of the chats `chats` says yes to are settled.
  ///
  /// - Returns: how many rows were settled.
  func failStaleSendingMessages(
    olderThan: Int64, in chats: @escaping @Sendable (_ conversationId: String) async throws -> Bool
  ) async throws -> Int

  /// The messages written while the socket was down and left `sending` for a connection (a first
  /// send that found none), oldest first, that nothing is sending now. They are read from memory:
  /// after a process death the rows are only a stale `sending`, which the first sweep of the
  /// process settles whatever its age. A held row the person cancelled or deleted, or a receipt
  /// settled, drops out of the list.
  ///
  /// The outbox replays them with `resendHeld(messageId:)` beside the `failed` messages, in the
  /// order they were written. They never pass through `failed`, so a bubble written offline reads
  /// as sending until it is sent.
  func heldOfflineMessages() async throws -> [Message]

  /// Sends the held message `messageId` (`heldOfflineMessages()`) from `sending`, claiming it with
  /// the same compare-and-set a flush uses; a row another attempt is sending is left to that
  /// attempt. Settles like `resendMessage(messageId:)`: `sent`, `failed` when the send fails,
  /// `sending` when an attachment's transfer holds it.
  ///
  /// - Returns: the message as it stands after the attempt, or nil once it is gone.
  func resendHeld(messageId: String) async throws -> Message?

  /// Settles the held message `messageId` (`heldOfflineMessages()`) `failed`: the outbox left it
  /// behind an older message of its chat whose replay failed. Out of the hold, it holds no message
  /// written after it, and it goes with a later replay of the outbox or the user's Retry. One that
  /// another attempt is sending right now is left to that attempt.
  func failHeld(messageId: String) async throws

  /// Confirms to `senderDid` that `ids` are now stored on this device: a `delivered` receipt
  /// (`https://didcomm.org/navia/1.0/delivered`, `docs/protocols/whistles.md`, "Messages, receipts
  /// and the ratchet").
  ///
  /// Sent over the same pairwise channel the messages arrived on, from the DID we speak as in
  /// `conversationId` (our pairwise or whistle DID; our group DID for a group) to `senderDid`.
  ///
  /// Call it only once the rows are committed, and never for a message that was dropped: the
  /// sender stops chasing a message on the strength of the receipt, so one sent early or wrongly
  /// promises something this device cannot honour.
  ///
  /// Best-effort: one attempt, no retry, and no failure is reported to the caller: a receipt is
  /// worth a tick mark, not a queue, and losing one costs the sender nothing but a glyph. The one
  /// thing that does propagate is `CancellationError`, so a caller in a task that is being torn
  /// down still unwinds instead of outliving its disconnect.
  ///
  /// - Parameters:
  ///   - conversationId: the conversation the messages were filed under.
  ///   - senderDid: the `from` DID the messages arrived from, which is where the receipt goes.
  ///   - ids: the message ids to confirm, at most 64 when the caller is `DeliveredReceiptQueue`,
  ///     which is where the handlers put a receipt and which batches the ids owed to one sender
  ///     into one call.
  func sendDeliveredReceipt(conversationId: String, senderDid: String, ids: [String]) async throws

  /// Applies a `delivered` receipt to one of our outbound messages (`docs/protocols/whistles.md`,
  /// "Messages, receipts and the ratchet"): `sending` or `sent` moves to `delivered` in one
  /// compare-and-set statement, and so does `failed` in a direct or whistle conversation.
  ///
  /// `sending` is accepted because a receipt can land while the send path is still working on the
  /// row: a group fan-out still packing for later members, or the moment between the socket write
  /// and the status write. The send path settles only from `sending`, so it finds the row already
  /// `delivered` and leaves it there.
  ///
  /// `failed` is accepted where the message has a single recipient, because an attempt can be
  /// marked failed after its frame has left the device: a send cancelled between the socket write
  /// and the settle, or a row recovered by `failStaleSendingMessages` after a process death. The
  /// receipt proves that recipient stored the message, so the row leaves the outbox. A group's
  /// `failed` row stays for the outbox: one member's receipt says nothing about the members whose
  /// copies never left, and the replay reaches them under the same id, while the confirming
  /// member's own copy is settled by `markRecipientDelivered`.
  ///
  /// A resend and a receipt can race for a `failed` row. `resendMessage` claims it only from
  /// `failed`, so whichever write lands first wins: a resend that loses sends nothing, and a
  /// resend that wins puts the row back in `sending`, which a receipt still moves, after which the
  /// send path's settle from `sending` leaves the `delivered` row alone. `delivered` and `read`
  /// are terminal.
  ///
  /// - Returns: true when this call moved the row; false when the row was in any other status or
  ///   does not exist.
  func markDelivered(messageId: String) async throws -> Bool

  /// Applies a `delivered` receipt from `recipientDid` to that recipient's copy of the group
  /// message `messageId` (`docs/protocols/groups.md`, "Reliability"): their copy moves to
  /// `delivered` from any earlier status, `failed` included, because the receipt proves the frame
  /// arrived, and the outbox owes them nothing more. The message's own status is `markDelivered`'s
  /// business.
  ///
  /// - Returns: true when this call moved that recipient's copy; false when it was already
  ///   `delivered`, or the message has no record of that recipient (a message sent before
  ///   per-recipient delivery was tracked, or a direct or whistle message).
  func markRecipientDelivered(messageId: String, recipientDid: String) async throws -> Bool

  /// Deletes a message (soft delete): its content is cleared and its row stays.
  ///
  /// An attachment message loses its items and this device's copies of their files with it, and
  /// no blob is deleted on the mediator (`docs/protocols/attachments.md`, "Lifetimes"), except for
  /// one of ours whose descriptor never left, which is cancelled instead, blobs first.
  func deleteMessage(messageId: String) async throws

  /// Marks `messageIds` of `conversationId` as read.
  func markMessagesAsRead(conversationId: String, messageIds: [String]) async throws

  /// Marks every message from someone else in `conversationId` read, however old, resets its
  /// unread count and clears the by-hand unread mark.
  func markConversationAsRead(conversationId: String) async throws

  /// `markConversationAsRead(conversationId:)` for each of `conversationIds`, in one transaction.
  func markConversationsRead(conversationIds: [String]) async throws

  /// Pins or unpins `conversationIds` to the top of the list, in one transaction.
  func setConversationsPinned(conversationIds: [String], pinned: Bool) async throws

  /// Mutes `conversationIds` until `mutedUntil` (`Int64.max` for always), or unmutes them when it
  /// is nil, in one transaction, then re-advertises each one's DID as
  /// `setConversationMuted(conversationId:mutedUntil:)` does.
  func setConversationsMuted(conversationIds: [String], mutedUntil: Int64?) async throws

  /// Archives or unarchives `conversationIds` in one transaction; archiving also unpins them.
  func setConversationsArchived(conversationIds: [String], archived: Bool) async throws

  /// Sets or clears the by-hand unread mark of `conversationIds`, in one transaction.
  func setConversationsMarkedUnread(conversationIds: [String], unread: Bool) async throws

  /// Hides or reveals `conversationIds`, in one transaction. A hidden conversation keeps routing,
  /// receiving and advertising as before; it is only left out of every list.
  func setConversationsHidden(conversationIds: [String], hidden: Bool) async throws

  /// The messages that match `query`.
  func searchMessages(query: String) async throws -> [Message]

  /// Creates a new conversation with its status (`pending` or `active`).
  func createConversation(_ conversation: Conversation) async throws -> Conversation

  /// Updates the conversation's status (such as `pending` to `active` when an invitation is
  /// accepted). Our DID in the conversation is then re-advertised as it stands
  /// (`docs/protocols/push.md`, "Advertise attributes and hints").
  func updateConversationStatus(conversationId: String, status: ConversationStatus) async throws

  /// Updates the conversation's status with optimistic locking: only when its status now is
  /// `expectedStatus`.
  ///
  /// A successful update re-advertises our DID in the conversation as it now stands, so a row
  /// turning `active` moves its DID to class `chat` (`docs/protocols/push.md`, "Advertise
  /// attributes and hints").
  ///
  /// - Returns: true when the status was updated, false when it did not match or there is no such
  ///   conversation.
  func updateConversationStatusWithLock(
    conversationId: String,
    expectedStatus: ConversationStatus,
    newStatus: ConversationStatus
  ) async throws -> Bool

  /// The account's note to self, created on the first call: an `active` conversation whose only
  /// participant is us. One that exists already is returned as it is, messages included, however
  /// many calls race: an account never has two.
  func getOrCreateNoteToSelf() async throws -> Conversation

  /// The conversation `conversationId`, if there is one.
  func getConversationById(_ conversationId: String) async throws -> Conversation?

  /// The pairwise conversation (direct, or an accepted whistle) that has `participantDid` as a
  /// participant: the one an inbound message from that DID is filed in.
  ///
  /// When several match, a conversation that is not `pending` wins over a `pending` one. A
  /// `pending` direct row is hidden from the chat list, so a leftover one must not capture
  /// messages meant for the `active` conversation with the same peer.
  func findConversationByParticipantDid(_ participantDid: String) async throws -> Conversation?

  /// Every `pending` direct conversation whose peer is `peerDid`.
  ///
  /// A `pending` direct row is the scanner waiting for INVITE-ACCEPT, and scanning the same QR code
  /// twice leaves one such row per scan: the same peer, each with its own pairwise DID of ours. The
  /// peer is the participant that is not the current user, compared by `userId` exactly, so a row
  /// where `peerDid` is our own DID or only part of a display name is not returned.
  func findPendingDirectConversations(peerDid: String) async throws -> [Conversation]

  /// Deletes a conversation and every local row that belongs to it.
  ///
  /// No protocol message goes to the other side, so it keeps its copy. Leaving a group is a
  /// separate operation, which the delete use case runs first for an `active` group; a leave still
  /// queued outlives the delete. Our DID in the conversation gets its closing advertise, on a
  /// connection that lists `push/1` (`docs/protocols/push.md`, "Advertise attributes and hints").
  ///
  /// With `forEveryone`, for an `active` direct chat, the request to the peer to delete it too is
  /// queued in the same transaction, in a table that outlives the conversation (the control
  /// outbox sends it, `chat-delete`). Any other conversation, or a `forEveryone` that finds the
  /// chat not `active`, is deleted as without it.
  func deleteConversation(_ conversationId: String, forEveryone: Bool) async throws

  /// Folds the `pending` direct conversation `conversationId` into `moveMessagesTo`, the direct
  /// conversation with the same peer, and deletes it. Like `deleteConversation`, nothing goes to
  /// the peer, and the removed row's DID gets its closing advertise.
  ///
  /// The status is checked again inside the same transaction as the delete, so a row that went
  /// `active` after the caller listed it is kept. Any message already filed in the row moves to
  /// `moveMessagesTo` with its unread count, rather than being deleted with it.
  ///
  /// - Returns: true when the row was removed; false, with nothing changed, when it is gone, is
  ///   not a `pending` direct conversation, or `moveMessagesTo` is not a direct conversation with
  ///   the same peer.
  func removePendingDirectConversation(_ conversationId: String, moveMessagesTo: String)
    async throws -> Bool

  /// Deletes the `pending` direct conversation `conversationId` if no message was filed in it. Our
  /// DID in it is left as it is: the invite that minted it may still be answered for someone else.
  ///
  /// - Returns: false, with nothing changed, when it holds a message, is gone or is not a `pending`
  ///   direct conversation.
  func removeEmptyPendingDirect(_ conversationId: String) async throws -> Bool

  /// Folds the active direct conversation `conversationId` into `keptId`, another active direct
  /// conversation, and deletes it: its messages move with their unread count, its contact goes and
  /// its DID gets the closing advertise. Nothing goes to the peer. A contact merge does this to the
  /// chat a repeated pairing made.
  ///
  /// - Returns: true when the row was folded; false, with nothing changed, when either is gone or
  ///   is not an active direct conversation.
  func foldDirectConversation(_ conversationId: String, into keptId: String) async throws -> Bool

  /// Mutes a conversation until `mutedUntil` (`Int64.max` for always), or unmutes it when that is
  /// nil. A muted conversation still receives messages; it is only left out of the unread badge,
  /// and, on a connection that lists `push/1`, a mute that lasts always re-advertises its DID
  /// without the `message` wake type (`docs/protocols/push.md`, "Advertise attributes and hints").
  /// A timed mute keeps the wake: nothing runs when it ends, so the wake would stay off for good.
  func setConversationMuted(conversationId: String, mutedUntil: Int64?) async throws

  /// Keeps `text` as the composer's draft of a conversation, with the message it replies to, or
  /// removes the draft when `text` is nil. Nothing is sent and no list order changes.
  func setConversationDraft(conversationId: String, text: String?, replyToId: String?)
    async throws

  /// Blocks or unblocks the contact of a direct conversation, then re-advertises our DID in it:
  /// blocked, it carries no `message` wake type and no `call`.
  func setConversationBlocked(conversationId: String, blocked: Bool) async throws

  /// The total unread count across active, unmuted conversations.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func observeUnreadCount() -> AsyncThrowingStream<Int, any Error>
}

extension MessageRepository {
  /// `deleteConversation(_:forEveryone:)` for this device only.
  public func deleteConversation(_ conversationId: String) async throws {
    try await deleteConversation(conversationId, forEveryone: false)
  }

  /// The flush at an accept: `sending` and `failed` rows both.
  public func flushWhistleQueue(conversationId: String) async throws {
    try await flushWhistleQueue(conversationId: conversationId, includeFailed: true)
  }

  /// A replay: it carries the time the message was written.
  public func resendMessage(messageId: String) async throws -> Message? {
    try await resendMessage(messageId: messageId, byUser: false)
  }

  /// A replay: it carries the time the message was written.
  public func resendToFailedRecipients(messageId: String) async throws -> Bool? {
    try await resendToFailedRecipients(messageId: messageId, byUser: false)
  }
}

extension MessageRepository {
  /// `failStaleSendingMessages(olderThan:in:)` of every chat.
  public func failStaleSendingMessages(olderThan: Int64) async throws -> Int {
    try await failStaleSendingMessages(olderThan: olderThan) { _ in true }
  }
}
