import NyxDomain

/// A `MessageReactionRepository` for tests that answers each chat with the stream it is given.
public final class FakeMessageReactionRepository: MessageReactionRepository {
  private let answer: @Sendable (String) -> AsyncThrowingStream<[MessageReaction], any Error>

  public init(
    answer: @escaping @Sendable (String) -> AsyncThrowingStream<[MessageReaction], any Error> = {
      _ in TestStreams.of()
    }
  ) {
    self.answer = answer
  }

  public func observeReactions(conversationId: String) -> AsyncThrowingStream<
    [MessageReaction], any Error
  > {
    answer(conversationId)
  }
}
