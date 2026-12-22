/// What the user's own actions tell the other devices of the account (navia's `docs/protocol.md`,
/// 7.7): each call queues one `sync` item for every other device and returns at once. An account
/// with one device queues nothing.
///
/// Nothing here sends by itself except what rides behind a frame the person wrote
/// (`PeerFrameFollower`) and the pass at connect (`flush()`); a `read` marker never starts a send.
public protocol SyncRecording: Sendable {
  /// A message or control frame of ours went to a peer and the mediator took it. `inner` is the
  /// inner message that was sealed, `{id, type, body, created_time}`, with a text `body`.
  func sent(conversationId: String, inner: String) async

  /// The chat `conversationId` was read up to `until` (epoch ms).
  func read(conversationId: String, until: Int64) async

  /// The mute, pin, archive, block or nickname of the chat changed: the item carries all five as
  /// they stand now.
  func conversationChanged(_ conversationId: String) async

  /// The messages with these wire ids were deleted on this device only.
  func localDelete(conversationId: String, wireIds: [String]) async

  /// The direct chat `conversationId` was deleted for everyone here: the other devices delete it
  /// too, as the peer's own `chat-delete` would.
  func chatDeleted(conversationId: String) async

  /// The account's name or privacy level (`standard`, `medium`, `maximum`) was changed here.
  func settingsChanged(name: String?, level: String?) async

  /// Sends what is queued. Called at connect, and when a ratchet session is made.
  func flush() async
}
