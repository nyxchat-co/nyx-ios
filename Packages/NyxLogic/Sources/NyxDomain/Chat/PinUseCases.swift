/// The pins on the messages of a chat, for the banner and the mark on each bubble.
public struct ObservePinsUseCase: Sendable {
  private let repository: any MessagePinRepository

  public init(repository: any MessagePinRepository) {
    self.repository = repository
  }

  public func callAsFunction(conversationId: String) -> AsyncThrowingStream<[MessagePin], any Error>
  {
    repository.observePins(conversationId: conversationId)
  }
}

/// The parameters of `SetMessagePinUseCase`: the message by its local id, and when the pin ends in
/// milliseconds since 1970 (0 for never), nil to take the pin off.
public struct SetMessagePinParams: Sendable, Hashable {
  public var messageId: String
  public var until: Int64?

  public init(messageId: String, until: Int64?) {
    self.messageId = messageId
    self.until = until
  }
}

/// Pins a message, or takes its pin off: the pin is stored and queued for the other side in one
/// transaction, then the control outbox is flushed on a task of its own, so leaving the chat right
/// after the choice does not cancel the send.
public final class SetMessagePinUseCase: UseCase {
  private let repository: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(repository: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.repository = repository
    self.flush = flush
  }

  @discardableResult
  public func callAsFunction(_ params: SetMessagePinParams) async throws -> PinOutcome {
    let outcome = try await repository.setPin(messageId: params.messageId, until: params.until)
    if outcome != .refused {
      Task { [flush] in _ = try? await flush() }
    }
    return outcome
  }
}
