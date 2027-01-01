import NyxDomain
import os

/// A directory that answers for the chats named: those cannot be written in yet.
public final class StubChatSetups: ChatSetupDirectory {
  private let notReady: OSAllocatedUnfairLock<Set<String>>
  private let word = OSAllocatedUnfairLock(initialState: Word())

  private struct Word: Sendable {
    var offers = false
    var answers = true
    var asked: [String] = []
    var explained: Set<String> = []
  }

  /// Whether a chat can be asked for here.
  public var offers: Bool {
    get { word.withLock { $0.offers } }
    set { word.withLock { $0.offers = newValue } }
  }

  /// Whether an ask can be made.
  public var answers: Bool {
    get { word.withLock { $0.answers } }
    set { word.withLock { $0.answers = newValue } }
  }

  /// The chats asked for, in order.
  public var asked: [String] { word.withLock { $0.asked } }

  /// The chats whose word was closed.
  public var explainedChats: Set<String> { word.withLock { $0.explained } }

  public func offersAsk() async -> Bool { offers }

  public func ask(_ conversationId: String) async -> Bool {
    word.withLock {
      $0.asked.append(conversationId)
      return $0.answers
    }
  }

  public func isExplained(_ conversationId: String) async -> Bool {
    word.withLock { $0.explained.contains(conversationId) }
  }

  public func explained(_ conversationId: String) async {
    word.withLock { _ = $0.explained.insert(conversationId) }
  }

  public init(_ notReady: Set<String> = []) {
    self.notReady = OSAllocatedUnfairLock(initialState: notReady)
  }

  /// The chats not set up from now on; a stream read before keeps its answer.
  public func set(_ ids: Set<String>) { notReady.withLock { $0 = ids } }

  public func observe(_ conversationId: String) -> AsyncStream<ChatSetup?> {
    let setup: ChatSetup? = contains(conversationId) ? .notSetUp : nil
    return AsyncStream {
      $0.yield(setup)
      $0.finish()
    }
  }

  public func observeNotReady() -> AsyncStream<Set<String>> {
    let ids = notReady.withLock { $0 }
    return AsyncStream {
      $0.yield(ids)
      $0.finish()
    }
  }

  public func isNotReady(_ conversationId: String) async -> Bool { contains(conversationId) }

  private func contains(_ id: String) -> Bool { notReady.withLock { $0.contains(id) } }
}
