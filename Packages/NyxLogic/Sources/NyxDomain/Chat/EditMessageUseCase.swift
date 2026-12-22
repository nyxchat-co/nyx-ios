public import NyxProtocol

/// The parameters of `EditMessageUseCase`: the message by its local id, its new text and the link
/// preview of that text, nil for none.
public struct EditMessageParams: Sendable, Hashable {
  public var messageId: String
  public var text: String
  public var linkPreview: LinkPreview?
  /// The members the new text names; only a group keeps them.
  public var mentions: [Mention]

  public init(
    messageId: String, text: String, linkPreview: LinkPreview? = nil, mentions: [Mention] = []
  ) {
    self.messageId = messageId
    self.text = text
    self.linkPreview = linkPreview
    self.mentions = mentions
  }
}

/// Edits a message of ours: the text is replaced here and the edit queued for the other side in
/// one transaction, then the control outbox is flushed on a task of its own, so leaving the chat
/// right after Send does not cancel the send, and a device that is offline keeps the edit owed
/// until it can go.
public final class EditMessageUseCase: UseCase {
  private let repository: any ControlOutboxRepository
  private let flush: FlushControlOutboxUseCase

  public init(repository: any ControlOutboxRepository, flush: FlushControlOutboxUseCase) {
    self.repository = repository
    self.flush = flush
  }

  @discardableResult
  public func callAsFunction(_ params: EditMessageParams) async throws -> EditOutcome {
    let outcome = try await repository.editMessage(
      messageId: params.messageId, text: params.text, linkPreview: params.linkPreview,
      mentions: params.mentions)
    if outcome == .edited {
      Task { [flush] in _ = try? await flush() }
    }
    return outcome
  }
}
