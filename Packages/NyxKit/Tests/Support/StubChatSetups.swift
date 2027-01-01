import NyxDomain
import os

/// A directory that answers for the chats named: those cannot be written in yet.
public final class StubChatSetups: ChatSetupDirectory {
  private let notReady: OSAllocatedUnfairLock<Set<String>>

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
