/// The reactions on the messages of a chat, for the strip under each bubble: nyx-android's
/// `ObserveReactionsUseCase`.
public struct ObserveReactionsUseCase: Sendable {
  private let repository: any MessageReactionRepository

  public init(repository: any MessageReactionRepository) {
    self.repository = repository
  }

  public func callAsFunction(conversationId: String) -> AsyncThrowingStream<
    [MessageReaction], any Error
  > {
    repository.observeReactions(conversationId: conversationId)
  }
}

/// The parameters of `ReactToMessageUseCase`: the message by its local id, and the emoji tapped.
public struct ReactToMessageParams: Sendable, Hashable {
  public var messageId: String
  public var emoji: String

  public init(messageId: String, emoji: String) {
    self.messageId = messageId
    self.emoji = emoji
  }
}

/// Reacts to a message with an emoji, or takes the reaction back when it is the one we hold: the
/// reaction is stored and queued for the other side in one transaction, then the control outbox is
/// flushed on a task of its own, so leaving the chat right after the tap does not cancel the send,
/// and a device that is offline keeps the reaction owed until it can go. nyx-android's
/// `ReactToMessageUseCase`.
public final class ReactToMessageUseCase: UseCase {
  private let repository: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(repository: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.repository = repository
    self.flush = flush
  }

  @discardableResult
  public func callAsFunction(_ params: ReactToMessageParams) async throws -> ReactionOutcome {
    let outcome = try await repository.react(messageId: params.messageId, emoji: params.emoji)
    if outcome != .refused {
      Task { [flush] in _ = try? await flush() }
    }
    return outcome
  }
}
