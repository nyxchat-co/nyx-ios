/// What the user's own actions tell the other devices of the account (navia's `docs/protocol.md`,
/// 7.7): each call queues one `sync` item for every other device and returns at once. An account
/// with one device queues nothing.
///
/// Nothing here sends by itself except what rides behind a frame the person wrote
/// (`PeerFrameFollower`) and the pass at connect (`flush()`); a `read` marker never starts a send.
public protocol SyncRecording: Sendable {
  /// A message or control frame of ours went to a peer and the mediator took it. `inner` is the
  /// inner message that was sealed, `{id, type, body, created_time}`, with a text `body`.
  /// `sentAt` (epoch ms) is when a message left this device, where its clock started; nil for a
  /// control frame.
  func sent(conversationId: String, inner: String, sentAt: Int64?) async

  /// The chat `conversationId` was read up to `until` (epoch ms). `wireIds` are the messages just
  /// marked, as far as they are known, the newest last.
  func read(conversationId: String, until: Int64, wireIds: [String]) async

  /// The mute, pin, archive, block or nickname of the chat changed: the item carries all five as
  /// they stand now.
  func conversationChanged(_ conversationId: String) async

  /// As `conversationChanged`, with what the person just did and no other change of the chat
  /// repeats: `sharingStopped` when our picture was switched off for its contact, `unread` when the
  /// chat was marked unread by hand or the mark taken off.
  func conversationChanged(_ conversationId: String, sharingStopped: Bool, unread: Bool?) async

  /// Our profile picture (`conversationId` nil), or the one we chose for the contact of that chat,
  /// changed or went.
  func pictureChanged(conversationId: String?) async

  /// The messages with these wire ids were deleted on this device only.
  func localDelete(conversationId: String, wireIds: [String]) async

  /// The direct chat `conversationId` is about to be deleted for everyone: where its items travel on
  /// the chat's own mailboxes, those are read now, since nothing names them once the chat is gone.
  func chatDeleting(conversationId: String) async

  /// The direct chat `conversationId` was deleted for everyone here: the other devices delete it
  /// too, as the peer's own `chat-delete` would.
  func chatDeleted(conversationId: String) async

  /// The direct chat `conversationId` ends here and no peer is told: it waited for the other
  /// person, or it was a second chat with a contact, and `moved` says that messages of it went to
  /// the chat that stays. The computers that were told of it delete it, but not one they may hold
  /// messages in that would go with it. Called in the transaction that takes the rows, and sends
  /// nothing: `sendSoon()` does.
  func chatEnded(conversationId: String, moved: Bool) async

  /// Sends what waits for no frame in a moment below Maximum, and nothing at Maximum.
  func sendSoon() async

  /// We removed `memberDid` from our group `groupId`: the other devices remove the member too.
  /// Called in the transaction of the removal, which fails with this, and sends nothing:
  /// `flushChat(_:)` does. `heard` is the removal of another device this one carried out; only the
  /// main device passes it on, since the linked ones have a pair with nobody else.
  func memberRemoved(groupId: String, memberDid: String, heard: HeardAction?) async throws

  /// We left `groupId`, asking the members to erase what we wrote or not: the other devices leave
  /// it too. Called as `memberRemoved` is.
  func groupLeft(groupId: String, erase: Bool, heard: HeardAction?) async throws

  /// We are about to leave `groupId`. Where the items of a chat travel on the chat's own mailbox, the
  /// leave closes it: the other devices are told now, and `groupLeft` then only drops what did not
  /// go. Does nothing at the other levels. `successor`, who takes the group over, stays on this
  /// phone with the queued leave, for a retry.
  func leaving(groupId: String, erase: Bool, heard: HeardAction?, successor: String?) async

  /// The leaves the other devices are still to be told of. One of a group we are still in was cut
  /// off between `leaving` and the leave itself.
  func queuedLeaves() async throws -> [QueuedLeave]

  /// Our member list `envelope` of `groupId` reached a member. Queues it for the linked devices,
  /// which are no members to be sent one; only the main device does.
  func rosterSent(groupId: String, envelope: String) async

  /// Sends what `memberRemoved`, `groupLeft` and `rosterSent` queued in `conversationId`.
  func flushChat(_ conversationId: String) async

  /// The person picked another level on this device: on the main one, a linked device's raise still
  /// to be taken is let go. Called before the level moves, which a kill or a lock can cut off.
  func levelPicked() async

  /// The account's name or privacy level (`standard`, `medium`, `maximum`) was changed here.
  func settingsChanged(name: String?, level: String?) async
  /// The level in force on the main device, said to the linked devices with no change under way.
  func tellLevel(_ level: String) async

  /// Sends what is queued, except what goes on an isolated mailbox (`IsolatedMailboxes`). Called
  /// at connect.
  func flush() async

  /// The link of the mailbox `did` authenticated at `authenticatedAt` (epoch ms): what was queued
  /// for it by then goes on that link. Nothing at the other levels.
  func flush(mailbox did: String, authenticatedAt: Int64) async

  /// A session with `peerDid` on our DID `ourDid` is ready. When `peerDid` is a device of ours and
  /// `ourDid` a chat's mailbox, what waited for the session leaves on it.
  func sessionReady(ourDid: String, peerDid: String) async
}

extension SyncRecording {
  public func sent(conversationId: String, inner: String) async {
    await sent(conversationId: conversationId, inner: inner, sentAt: nil)
  }
  public func sessionReady(ourDid: String, peerDid: String) async {}
  public func chatEnded(conversationId: String, moved: Bool) async {}
  public func sendSoon() async {}
}

/// A leave of `groupId` made here `at` (epoch ms) that is queued for the other devices; `erase` is
/// what it asks the members, and `successor` the member picked to take the group over.
public struct QueuedLeave: Sendable, Hashable {
  public let groupId: String
  public let erase: Bool
  public let at: Int64
  public let successor: String?

  public init(groupId: String, erase: Bool, at: Int64, successor: String? = nil) {
    self.groupId = groupId
    self.erase = erase
    self.at = at
    self.successor = successor
  }
}

/// What another device of ours did, as its `sent` item carries it: the `id` of the frame and when
/// it was, `at` (epoch ms).
public struct HeardAction: Sendable, Hashable {
  public let id: String
  public let at: Int64

  public init(id: String, at: Int64) {
    self.id = id
    self.at = at
  }
}
