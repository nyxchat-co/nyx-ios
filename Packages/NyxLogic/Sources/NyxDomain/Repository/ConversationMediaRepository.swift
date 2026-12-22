/// The lists behind a conversation's media screen: its pictures and videos, its files, and the
/// messages whose text may hold a link (nyx-android's `ConversationMediaRepository`).
///
/// Each stream is a window of the newest rows, `limit` of them, and says in `hasMore` whether older
/// rows exist; a larger window is a new stream. A message deleted for everyone, a view-once one and
/// one whose time ran out at `now` (epoch millis) are never in it. Cold: each stream reads the
/// store when it is iterated and yields again on every change, until the caller stops iterating.
/// Nothing here reaches the network.
public protocol ConversationMediaRepository: Sendable {
  /// The pictures and videos of `conversationId`, newest message first, each message's items in
  /// item order. A hidden conversation is read by its own id like any other.
  func observeMedia(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<ConversationMediaItem>, any Error
  >

  /// The files of `conversationId`: every item that is neither a picture or video nor a voice note
  /// as the chat shows it, in the order of `observeMedia(conversationId:now:limit:)`.
  func observeFiles(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<ConversationMediaItem>, any Error
  >

  /// The messages of `conversationId` whose text may hold a web link, in the same order.
  func observeLinkMessages(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<LinkMessage>, any Error
  >
}
