import NyxProtocol

/// How long what a removed message leaves behind is kept.
public enum MessageRetention {
  /// How long a tombstone gates a resend. The mediator holds a frame for its devices for less than
  /// this.
  public static let tombstoneMs: Int64 = 35 * 24 * 60 * 60 * 1_000
}

/// What the receiver did with a control frame.
public enum ControlOutcome: String, Sendable, Hashable {
  /// The frame changed a row.
  case applied = "applied"

  /// The target has not arrived: the op waits, and applies when it is stored.
  case parked = "parked"

  /// The frame changed nothing: a replay, an older counter, a refused target, a tombstoned or
  /// deleted message.
  case ignored = "ignored"
}

/// What the `chat-timer`, `reaction`, `pin`, `message-edit`, `profile` and `group-info` frames change in the database:
/// nyx-android's `MessageControlRepository`. Every method is one transaction and nothing else: no
/// notification, hint, receipt, unread or conversation-timestamp change. A database failure
/// throws, so the inbound journal keeps the frame and runs it again; a frame that is simply not
/// applicable returns `ControlOutcome.ignored`.
public protocol MessageControlRepository: Sendable {
  /// Adopts `timer` from `byDid` as the setting of `conversationId` when it supersedes the stored
  /// one, and writes the system line, in one transaction.
  ///
  /// - Parameter receivedAt: when the frame reached the mediator, which the system line is drawn
  ///   at.
  /// - Returns: whether the setting changed.
  func applyChatTimer(
    conversationId: String, byDid: String, timer: ChatTimer, receivedAt: Int64
  ) async throws -> Bool

  /// Adopts `name` as the name of `peerDid` in the direct chat `conversationId` when its revision
  /// is above the stored one: the chat's participant, the contact and the revision change, and a
  /// system line says so when the name is not the one held, in one transaction. The contact's
  /// nickname is not touched.
  ///
  /// - Parameter receivedAt: when the frame reached the mediator, which the system line is drawn
  ///   at.
  /// - Returns: whether the name was newer.
  func applyPeerName(
    conversationId: String, peerDid: String, name: ProfileName, receivedAt: Int64
  ) async throws -> Bool

  /// Adopts `name` as the name of the group member `memberDid` when its revision is above the
  /// stored one, in the member table and in the conversation's participant list. No system line.
  ///
  /// - Returns: whether the name was newer.
  func applyMemberName(groupId: String, memberDid: String, name: ProfileName) async throws -> Bool

  /// Adopts `name` as the name of the group `groupId` when `byDid` is its creator and the revision
  /// is above the stored one, with a system line when the name changed, in one transaction.
  ///
  /// - Returns: whether the name was adopted.
  func applyGroupName(
    groupId: String, byDid: String, name: ProfileName, receivedAt: Int64
  ) async throws -> Bool

  /// Whether our row of `groupId` records its creator yet; until it does no `group-info` frame
  /// can be checked.
  func hasGroupCreator(groupId: String) async throws -> Bool

  /// Adopts `avatar` as the picture of `peerDid` in the direct chat `conversationId` when its
  /// revision is above the stored one: the picture is stored, or deleted for a removal, with the
  /// revision, in one transaction. No system line.
  ///
  /// - Returns: whether the picture was newer.
  func applyPeerAvatar(conversationId: String, peerDid: String, avatar: ProfileAvatar)
    async throws -> Bool

  /// Adopts `avatar` as the picture of the group `groupId` when `byDid` is its creator and the
  /// revision is above the stored one, with a system line, in one transaction.
  ///
  /// - Returns: whether the picture was adopted.
  func applyGroupAvatar(
    groupId: String, byDid: String, avatar: ProfileAvatar, receivedAt: Int64
  ) async throws -> Bool

  /// Sets `reactorDid`'s reaction to the message `body` names, or parks the op when it is not
  /// stored: it waits for the message, and applies when it arrives. `payload` is the frame body, as
  /// a parked op keeps it.
  func applyReaction(
    conversationId: String, reactorDid: String, body: ReactionBody, payload: String
  ) async throws -> ControlOutcome

  /// Pins or unpins the message `body` names for `actorDid`, or parks the op when it is not
  /// stored: it waits for the message, and applies when it arrives. A pin that applies writes the
  /// system line. `payload` is the frame body, as a parked op keeps it.
  func applyPin(
    conversationId: String, actorDid: String, body: PinBody, payload: String
  ) async throws -> ControlOutcome

  /// Edits the message `authorDid` sent as `body.id`, or parks the op when it is not stored.
  /// `payload` is the frame body, as a parked op keeps it.
  func applyEdit(
    conversationId: String, authorDid: String, body: MessageEditBody, payload: String
  ) async throws -> ControlOutcome

  /// Applies what is parked for messages that are stored by now: a history that was filed brings
  /// messages that never arrived one by one.
  func applyParked() async throws

  /// Removes the parked ops older than their retention, the tombstones past their `purge_at` and
  /// the group frames kept for senders no roster named, past their age.
  ///
  /// - Returns: how many rows went.
  func pruneExpired() async throws -> Int
}
