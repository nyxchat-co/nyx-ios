/// Why a linked device at Maximum cannot write in a chat: the chat does not work on it yet.
public enum ChatSetup: Sendable, Equatable {
  /// A chat the link brought: it gets no DID by itself.
  case notSetUp
  /// A chat that waits for its turn, or for the main device to name its new DID.
  case beingSetUp
}

public protocol ChatSetupDirectory: Sendable {
  /// The answer for the chat `conversationId`, nil where it can be written in, then each change.
  func observe(_ conversationId: String) -> AsyncStream<ChatSetup?>

  /// The chats with such a reason, anew at each change: none of them is a target of a forward or a
  /// share, takes a call, or is offered a delete that reaches the other side.
  func observeNotReady() -> AsyncStream<Set<String>>

  /// Whether the chat `conversationId` has such a reason now.
  func isNotReady(_ conversationId: String) async -> Bool

  /// The chats no call is offered in here: those of `observeNotReady`, and any this device may not
  /// call from.
  func observeNoCall() -> AsyncStream<Set<String>>
}

extension ChatSetupDirectory {
  public func observeNoCall() -> AsyncStream<Set<String>> { observeNotReady() }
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

  /// `ChatSetupDirectory.observeNotReady()`.
  public func notReady() -> AsyncStream<Set<String>> {
    directory.observeNotReady()
  }
}
