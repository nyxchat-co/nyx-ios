/// Sets a chat's disappearing-messages lifetime and sends it to the other side: the change is
/// stored with its system line and queued in one transaction, then the outbox is flushed, so a
/// device that is offline keeps the frame owed until it can go. The flush runs on a task of its
/// own: leaving the chat right after the choice does not cancel the send. nyx-android's
/// `SetChatTimerUseCase`.
public final class SetChatTimerUseCase: UseCase {
  private let repository: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(repository: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.repository = repository
    self.flush = flush
  }

  /// Sets the lifetime of `params.conversationId` to `params.secs` (0 for off).
  ///
  /// - Returns: what changed; the flush is started for a change and not waited for.
  @discardableResult
  public func callAsFunction(_ params: SetChatTimerParams) async throws -> TimerChange {
    let change = try await repository.setChatTimer(
      conversationId: params.conversationId, secs: params.secs)
    if change == .changed {
      Task { [flush] in _ = try? await flush() }
    }
    return change
  }
}

/// The parameters of `SetChatTimerUseCase`: the chat, and its lifetime in seconds, 0 for off.
public struct SetChatTimerParams: Sendable, Hashable {
  public var conversationId: String
  public var secs: Int

  public init(conversationId: String, secs: Int) {
    self.conversationId = conversationId
    self.secs = secs
  }
}
