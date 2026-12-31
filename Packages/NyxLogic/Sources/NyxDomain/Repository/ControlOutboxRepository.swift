import Foundation
import NyxProtocol

/// What `ControlOutboxRepository.setChatTimer(conversationId:secs:)` did.
public enum TimerChange: Sendable, Hashable {
  /// The setting changed, the system line is written and every recipient is owed the frame.
  case changed

  /// The chat already has this lifetime; nothing was written.
  case unchanged

  /// The chat cannot carry the setting (a whistle, a note, a closed or pending chat), or the
  /// lifetime is out of range.
  case refused
}

/// What one `ControlOutboxRepository.flush()` pass did.
public struct ControlFlushSummary: Sendable, Hashable {
  /// Frames the mediator ACKed.
  public var sent: Int
  /// Rows dropped because they can never be sent (a refusal, a recipient who left, a closed chat,
  /// an age past the bound).
  public var dropped: Int
  /// Rows still owed after the pass.
  public var owed: Int

  public init(sent: Int, dropped: Int, owed: Int) {
    self.sent = sent
    self.dropped = dropped
    self.owed = owed
  }
}

/// The control frames this device owes its peers, kept in `message_control_outbox` until the
/// mediator ACKs them (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"):
/// nyx-android's `ControlOutboxRepository`. A `TIMER` row says "recipient R is owed the current
/// state of this chat's timer", a `REACTION` row "R is owed our reaction to this message as it
/// stands" and an `EDIT` row "R is owed the text this message of ours holds now"; the frame is
/// built from what the row names when it goes out, so a timer or a reaction changed twice, or a
/// message edited twice, while a recipient was offline costs it one frame with the last value.
public protocol ControlOutboxRepository: Sendable {
  /// Sets the disappearing-messages lifetime of `conversationId` to `secs` (0 is off), as one
  /// transaction: the next revision is stored, the system line says we changed it, and one row per
  /// recipient is queued. Sending is `flush()`'s job.
  func setChatTimer(conversationId: String, secs: Int) async throws -> TimerChange

  /// Owes `peerDid` the current timer of each direct chat with it under `ourDid` that has had one
  /// set: one `TIMER` row per chat, no system line and no change to the chat. A peer restored from
  /// a backup may not hold the setting, and a resend of history carries each older message under
  /// its own lifetime, which is not the setting. Sending is `flush()`'s job.
  func owePeerTimer(ourDid: String, peerDid: String) async throws

  /// Stores `name` as our display name under a new revision, renames our own rows in every group,
  /// and owes the new name to the peer of every active, unblocked direct chat and to every other
  /// member of every active group, in one transaction. Sending is `flush()`'s job.
  ///
  /// - Returns: false when the revision cannot move on and nothing was written.
  func setDisplayName(_ name: String) async throws -> Bool

  /// Renames the group `groupId` we created to `name` (cleaned as a received name is): the name and
  /// its new revision are stored with the system line, and every other member is owed the frame,
  /// in one transaction. Sending is `flush()`'s job.
  ///
  /// - Returns: whether the group was renamed: false for a group we did not create, one that is
  ///   not active, a blank name and the name it already has.
  func renameGroup(groupId: String, name: String) async throws -> Bool

  /// Sets our picture to `jpeg` (a JPEG of at most 256 px and 32 768 bytes), or removes it when
  /// nil, under a new revision, and owes it to the peer of every active, unblocked direct chat we
  /// show it to, in one transaction. Never to a group member who is not a contact, never to a
  /// whistle. Sending is `flush()`'s job.
  ///
  /// - Returns: false when the revision cannot move on and nothing was written.
  func setAvatar(_ jpeg: Data?) async throws -> Bool

  /// Shows or hides our picture to the peer of the direct chat `conversationId`: the choice is
  /// stored and, when we have a picture, the peer is owed it (or its removal) under a new
  /// revision. Sending is `flush()`'s job.
  ///
  /// - Returns: false for a chat that is not a direct one, or when the revision cannot move on.
  func setShareAvatar(conversationId: String, share: Bool) async throws -> Bool

  /// Sets the picture of the group `groupId` we created to `jpeg`, or removes it when nil: the
  /// picture, its new revision and the system line are stored and every other member is owed the
  /// frame, in one transaction. Sending is `flush()`'s job.
  ///
  /// - Returns: false for a group we did not create, one that is not active, or when the revision
  ///   cannot move on.
  func setGroupAvatar(groupId: String, jpeg: Data?) async throws -> Bool

  /// Owes the peer of the direct chat `conversationId` our current name, once the chat is active
  /// or unblocked, when we have ever changed it. A peer may have scanned a code older than the
  /// name.
  ///
  /// A name goes out behind a frame that wakes the peer anyway, so a change never wakes a phone on
  /// its own. `handshake` is true when the chat has just been agreed: the frame then goes at once,
  /// since a new contact needs the name; an unblock is false and waits.
  func owePeerProfile(conversationId: String, handshake: Bool) async throws

  /// Owes `peerDid` our current name in each direct chat, and in each group, it shares with us
  /// under `ourDid`, and the group's name where we created it: a peer restored from a backup, or
  /// whose ratchet was reset, may not hold them. No system line and no change to the chat.
  func owePeerProfile(ourDid: String, peerDid: String) async throws

  /// Owes `memberDids`, members just added to the group `groupId`, its name when we created the
  /// group and its name was ever set.
  func oweGroupInfo(groupId: String, memberDids: [String]) async throws

  /// Taps `emoji` on the message `messageId` (a local id): our reaction to it becomes `emoji`, or is
  /// removed when it already was, so a person holds at most one. The reaction row is written and
  /// one `REACTION` row per recipient is queued in one transaction, which runs to the end even when
  /// the caller is cancelled. Sending is `flush()`'s job.
  func react(messageId: String, emoji: String) async throws -> ReactionOutcome

  /// Pins the message `messageId` (a local id) until `until`, in milliseconds since 1970 with 0 for
  /// never, or takes its pin off when `until` is nil: the pin row, the system line for a pin and
  /// one `PIN` row per recipient are written in one transaction, which runs to the end even when
  /// the caller is cancelled. A fourth pin drops the oldest one here, as it does on every device.
  /// Sending is `flush()`'s job.
  func setPin(messageId: String, until: Int64?) async throws -> PinOutcome

  /// Replaces the text of our message `messageId` (a local id) with `text`, and its link preview
  /// with `linkPreview` (nil for none; a preview whose url is not in `text` is dropped), in one
  /// transaction that runs to the end even when the caller is cancelled: the row, the quotes of it
  /// and the "edited" mark change, the counter moves on, and one `EDIT` row per recipient is
  /// queued. The packed copy of the old text in Navia's store goes after the commit. The message's
  /// status, time, unread state and lifetime stay as they are. Sending is `flush()`'s job.
  func editMessage(
    messageId: String, text: String, linkPreview: LinkPreview?, mentions: [Mention]
  ) async throws
    -> EditOutcome

  /// Sends what is owed, except what a chat with an isolated mailbox owes
  /// (`IsolatedMailboxes`), which waits for a trigger of its own. One pass at a time: a call while another runs returns at once, and the
  /// pass that holds the lock runs again for it. A row that fails does not end the pass; a
  /// connection that is gone, a rate limit or a locked app does.
  func flush() async throws -> ControlFlushSummary

  /// `flush()` as the connection comes up: what is owed to the account's other devices goes after
  /// the peers' frames. Any other pass leaves that to the frames the person writes.
  func flushAtConnect() async throws -> ControlFlushSummary

  /// The person did something in the chat `key`, a conversation id, or our DID of a chat that is
  /// gone: what that chat owes may bring its mailbox up, as their own message does. Sends like
  /// `flush()`.
  func flush(actedIn key: String) async throws -> ControlFlushSummary

  /// Sends what was owed from the mailbox `ourDid` when its link authenticated at
  /// `authenticatedAt` (epoch ms), and nothing of a chat that speaks from another DID; the sync
  /// items of that mailbox go behind it. It wakes no link.
  func flush(from ourDid: String, authenticatedAt: Int64) async throws -> ControlFlushSummary

  /// Sends what a chat with an isolated mailbox owes `pair.peerDid` from `pair.ourDid`, now that the
  /// pair has a session: a frame that found none waited for it. It wakes no link.
  func flush(sessionOf pair: RatchetPair) async throws -> ControlFlushSummary
}

extension ControlOutboxRepository {
  public func flushAtConnect() async throws -> ControlFlushSummary {
    try await flush()
  }

  public func flush(actedIn key: String) async throws -> ControlFlushSummary {
    try await flush()
  }

  public func flush(sessionOf pair: RatchetPair) async throws -> ControlFlushSummary {
    try await flush()
  }
}
