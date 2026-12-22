import NyxFoundation

/// Sends our current name to the peer of the direct chat when the chat goes active or is
/// unblocked, since a code the peer scanned may be older than the last rename, and a block drops
/// what we send. Never throws: the chat is already in the state it was asked to reach. The flush
/// runs on a task of its own.
public struct OwePeerProfileUseCase: Sendable {
  private let controlOutbox: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase
  private let log: NyxLog

  public init(controlOutbox: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.controlOutbox = controlOutbox
    self.flush = flush
    self.log = NyxLog(.chat)
  }

  public func callAsFunction(_ conversationId: String, handshake: Bool) async {
    do {
      try await controlOutbox.owePeerProfile(conversationId: conversationId, handshake: handshake)
    } catch {
      log.warning("Our name was not owed to the chat: \(errorTypeName(error))")
      return
    }
    Task { [flush] in _ = try? await flush() }
  }
}
