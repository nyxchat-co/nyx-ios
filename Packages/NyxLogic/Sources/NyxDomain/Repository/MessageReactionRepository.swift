/// The reactions held on a chat's messages, read from `message_reactions`: ours and everyone
/// else's, the ones that arrived as `reaction` frames and the ones we tapped. nyx-android's
/// `MessageReactionRepository`. Setting ours is `ControlOutboxRepository.react(messageId:emoji:)`,
/// since it is written together with the frames it owes.
public protocol MessageReactionRepository: Sendable {
  /// The reactions on the messages of `conversationId`, oldest first, which ends when the app
  /// locks. A removed reaction is not one. It emits again as one is added, replaced or removed, and
  /// drops the reactions of a message that is deleted or expires.
  func observeReactions(conversationId: String) -> AsyncThrowingStream<[MessageReaction], any Error>
}
