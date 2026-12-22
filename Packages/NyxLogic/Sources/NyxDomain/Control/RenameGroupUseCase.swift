/// Renames a group we created and sends the new name to its members. The change is stored with its
/// system line and queued in one transaction, then the outbox is flushed on a task of its own, so
/// leaving the chat right after does not cancel the send. Only the creator may rename: the
/// repository refuses anyone else.
public struct RenameGroupUseCase: Sendable {
  private let controlOutbox: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(controlOutbox: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.controlOutbox = controlOutbox
    self.flush = flush
  }

  /// - Returns: whether the group was renamed.
  public func callAsFunction(groupId: String, name: String) async throws -> Bool {
    let renamed = try await controlOutbox.renameGroup(groupId: groupId, name: name)
    if renamed { Task { [flush] in _ = try? await flush() } }
    return renamed
  }
}
