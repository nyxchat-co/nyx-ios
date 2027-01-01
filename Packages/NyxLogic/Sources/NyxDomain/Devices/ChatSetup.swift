/// Why a linked device at Maximum cannot write in a chat: the chat does not work on it yet.
public enum ChatSetup: Sendable, Equatable {
  /// A chat the link brought: it gets no DID by itself.
  case notSetUp
  /// A chat that waits for its turn, or for the main device to name its new DID.
  case beingSetUp
  /// One the person asked for, for the first minutes: it is on its way.
  case settingUp
  /// One the person asked for that the main device has not answered: it has to be open.
  case waitingForMain
}

public protocol ChatSetupDirectory: Sendable {
  /// The answer for the chat `conversationId`, nil where it can be written in, then each change.
  func observe(_ conversationId: String) -> AsyncStream<ChatSetup?>

  /// The chats with such a reason, anew at each change: none of them is a target of a forward or a
  /// share, takes a call, or is offered a delete that reaches the other side.
  func observeNotReady() -> AsyncStream<Set<String>>

  /// Whether the chat `conversationId` has such a reason now.
  func isNotReady(_ conversationId: String) async -> Bool

  /// Whether a chat with such a reason can be asked for: on a linked device at Maximum whose pair
  /// with the main one is a mailbox, and whose main one keeps a report until the chat has moved.
  func offersAsk() async -> Bool

  /// The person asks for the chat `conversationId` to be set up on this device now. The ask goes on
  /// though the screen is left. False where it cannot be made.
  func ask(_ conversationId: String) async -> Bool

  /// Whether the person has closed the word on the chat `conversationId` that offers to set it up
  /// (`offer`), or the one that only explains: that one does not come up by itself again. The two
  /// are kept apart.
  func isShown(_ conversationId: String, offer: Bool) async -> Bool

  /// That word was closed.
  func shown(_ conversationId: String, offer: Bool) async

  /// The chats no call is offered in here: those of `observeNotReady`, and any this device may not
  /// call from.
  func observeNoCall() -> AsyncStream<Set<String>>
}

extension ChatSetupDirectory {
  public func offersAsk() async -> Bool { false }
  public func ask(_ conversationId: String) async -> Bool { false }
  public func isShown(_ conversationId: String, offer: Bool) async -> Bool { true }
  public func shown(_ conversationId: String, offer: Bool) async {}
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

  /// `ChatSetupDirectory.offersAsk()`.
  public func offersAsk() async -> Bool { await directory.offersAsk() }

  /// `ChatSetupDirectory.ask(_:)`.
  public func ask(_ conversationId: String) async -> Bool { await directory.ask(conversationId) }

  /// `ChatSetupDirectory.isShown(_:offer:)`.
  public func isShown(_ conversationId: String, offer: Bool) async -> Bool {
    await directory.isShown(conversationId, offer: offer)
  }

  /// `ChatSetupDirectory.shown(_:offer:)`.
  public func shown(_ conversationId: String, offer: Bool) async {
    await directory.shown(conversationId, offer: offer)
  }
}
