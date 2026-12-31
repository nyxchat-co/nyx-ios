/// Why a linked device at Maximum cannot write in a chat: it has no DID of its own there.
public enum ChatSetup: Sendable, Equatable {
  /// A chat the link brought: it gets no DID by itself.
  case notSetUp
  /// A chat made after the link, which waits for its turn.
  case beingSetUp
}

public protocol ChatSetupDirectory: Sendable {
  /// The answer for the chat `conversationId`, nil where it can be written in, then each change.
  func observe(_ conversationId: String) -> AsyncStream<ChatSetup?>
}

/// `ChatSetupDirectory.observe(_:)`.
public struct ObserveChatSetupUseCase: Sendable {
  private let directory: any ChatSetupDirectory

  public init(directory: any ChatSetupDirectory) {
    self.directory = directory
  }

  public func callAsFunction(_ conversationId: String) -> AsyncStream<ChatSetup?> {
    directory.observe(conversationId)
  }
}
