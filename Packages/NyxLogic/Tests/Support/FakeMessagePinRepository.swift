import NyxDomain

/// A `MessagePinRepository` for tests that answers each chat with the stream it is given.
public final class FakeMessagePinRepository: MessagePinRepository {
  private let answer: @Sendable (String) -> AsyncThrowingStream<[MessagePin], any Error>

  public init(
    answer: @escaping @Sendable (String) -> AsyncThrowingStream<[MessagePin], any Error> = {
      _ in TestStreams.of()
    }
  ) {
    self.answer = answer
  }

  public func observePins(conversationId: String) -> AsyncThrowingStream<[MessagePin], any Error> {
    answer(conversationId)
  }
}
