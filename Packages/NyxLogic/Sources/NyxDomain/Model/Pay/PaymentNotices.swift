import Foundation
import os

/// The chats whose last send was refused because nobody has paid for the recipient and the wallet
/// has no token to: the chat shows "You can reply when <name> writes to you", and the message
/// waits instead of failing. The set outlives a restart; a send that goes through takes the chat
/// out.
public protocol PaymentNotices: Sendable {
  /// Puts the chat in the set.
  func needsSubscription(conversationID: String)

  /// Takes the chat out of the set.
  func cleared(conversationID: String)

  /// The chats now.
  func parked() -> Set<String>

  /// The set now, and every change to it.
  func observe() -> AsyncStream<Set<String>>
}

/// The set kept in the encrypted preferences (`pay_parked`, as Android keeps it).
public final class PreferencesPaymentNotices: PaymentNotices {
  static let key = "pay_parked"

  private struct State {
    var chats: Set<String>
    var observers: [UInt64: AsyncStream<Set<String>>.Continuation] = [:]
    var next: UInt64 = 0
  }

  private let preferences: any AutoDownloadPreferences
  private let state: OSAllocatedUnfairLock<State>

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
    let stored = (try? preferences.getString(Self.key)).flatMap { $0 }
      .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }
    state = OSAllocatedUnfairLock(initialState: State(chats: Set(stored ?? [])))
  }

  public func needsSubscription(conversationID: String) {
    update { $0.insert(conversationID).inserted }
  }

  public func cleared(conversationID: String) {
    update { $0.remove(conversationID) != nil }
  }

  public func parked() -> Set<String> { state.withLock { $0.chats } }

  public func observe() -> AsyncStream<Set<String>> {
    let (stream, continuation) = AsyncStream.makeStream(of: Set<String>.self)
    let id = state.withLock { state in
      defer { state.next &+= 1 }
      state.observers[state.next] = continuation
      continuation.yield(state.chats)
      return state.next
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.observers.removeValue(forKey: id) }
    }
    return stream
  }

  private func update(_ change: @Sendable (inout Set<String>) -> Bool) {
    state.withLock { state in
      guard change(&state.chats) else { return }
      let text = (try? JSONEncoder().encode(state.chats.sorted()))
        .map { String(decoding: $0, as: UTF8.self) }
      if let text { try? preferences.putString(Self.key, text) }
      for observer in state.observers.values { observer.yield(state.chats) }
    }
  }
}
