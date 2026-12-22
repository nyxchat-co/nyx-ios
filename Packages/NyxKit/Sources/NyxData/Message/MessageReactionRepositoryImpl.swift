import NyxDomain
import NyxPersistence

/// `MessageReactionRepository` over the message store: nyx-android's
/// `MessageReactionRepositoryImpl`.
public final class MessageReactionRepositoryImpl: MessageReactionRepository {
  private let messageStore: MessageStore

  public init(messageStore: MessageStore) {
    self.messageStore = messageStore
  }

  public func observeReactions(conversationId: String) -> AsyncThrowingStream<
    [MessageReaction], any Error
  > {
    mapStream(messageStore.observeReactions(conversationId: conversationId)) { rows in
      rows.compactMap { row in
        row.emoji.map {
          MessageReaction(
            messageId: row.messageId, reactorDid: row.reactorDid, emoji: $0, at: row.at)
        }
      }
    }
  }
}
