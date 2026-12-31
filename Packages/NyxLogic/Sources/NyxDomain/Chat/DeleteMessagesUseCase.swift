/// Deletes the messages the user selected, for the user alone or as a request to everyone in the
/// chat (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet").
///
/// A delete for everyone erases the messages here and queues the request in one transaction, then
/// flushes the control outbox on a task of its own: leaving the chat right after the tap does not
/// cancel the send, and a device that is offline keeps the request owed until it can go.
public final class DeleteMessagesUseCase: Sendable {
  private let repository: any MessageDeletionRepository
  private let flush: FlushControlOutboxUseCase

  public init(repository: any MessageDeletionRepository, flush: FlushControlOutboxUseCase) {
    self.repository = repository
    self.flush = flush
  }

  /// Removes `messageIds` of `conversationId` from this device only; how many went and how many
  /// stay.
  public func forMe(conversationId: String, messageIds: [String]) async throws -> DeleteForMeResult
  {
    try await repository.deleteForMe(conversationId: conversationId, messageIds: messageIds)
  }

  /// Asks the other side of `conversationId` to remove `messageIds` and erases them here. All or
  /// nothing: 0 when any one of them is not ours to delete for everyone, or the chat takes none.
  public func forEveryone(conversationId: String, messageIds: [String]) async throws -> Int {
    let deleted = try await repository.deleteForEveryone(
      conversationId: conversationId, messageIds: messageIds)
    if deleted > 0 {
      Task { [flush] in _ = try? await flush(actedIn: conversationId) }
    }
    return deleted
  }
}
