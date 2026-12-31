import NyxDomain
import os

/// An in-memory `ScheduledMessageRepository` that behaves as the table does: `rows` are the
/// messages waiting for their time, a claim takes one out and records it in `claims`, and every
/// change moves the time `observeNextScheduledAt()` reports.
public final class FakeScheduledMessageRepository: ScheduledMessageRepository {
  private struct State: Sendable {
    var rows: [Message] = []
    var claims: [Claim] = []
    var claimsInTurn: [Bool] = []
    var claimFails: Set<String> = []
  }

  /// A row `sendScheduled(_:at:)` took.
  public struct Claim: Sendable, Hashable {
    public let messageId: String
    public let at: Int64
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let next = FakeValueStream<Int64?>(nil)

  public init() {}

  /// Whether each claim was made as a send nobody asked for in its chat just now (`SendsInTurn`).
  public var claimsInTurn: [Bool] { state.withLock { $0.claimsInTurn } }

  /// The messages still waiting.
  public var rows: [Message] {
    get { state.withLock { $0.rows } }
    set {
      state.withLock { $0.rows = newValue }
      publish()
    }
  }

  /// The sends that were claimed, in order.
  public var claims: [Claim] { state.withLock { $0.claims } }

  /// Ids whose claim another send wins first: `sendScheduled(_:at:)` answers nil for them.
  public var claimFails: Set<String> {
    get { state.withLock { $0.claimFails } }
    set { state.withLock { $0.claimFails = newValue } }
  }

  private func publish() {
    next.set(state.withLock { $0.rows.compactMap(\.scheduledAt).min() })
  }

  private func change(_ messageId: String, _ edit: (inout Message) -> Void) -> Bool {
    let found = state.withLockUnchecked { state in
      guard let index = state.rows.firstIndex(where: { $0.id == messageId }) else { return false }
      edit(&state.rows[index])
      return true
    }
    publish()
    return found
  }

  public func storeScheduled(_ message: Message) async throws -> Message {
    state.withLock { $0.rows.append(message) }
    publish()
    return message
  }

  public func sendScheduled(_ messageId: String, at: Int64) async throws -> Message? {
    let claimed = state.withLock { state -> Message? in
      guard !state.claimFails.contains(messageId),
        let index = state.rows.firstIndex(where: { $0.id == messageId })
      else { return nil }
      state.claims.append(Claim(messageId: messageId, at: at))
      state.claimsInTurn.append(SendsInTurn.active)
      var row = state.rows.remove(at: index)
      row.status = .sending
      row.timestamp = at
      row.scheduledAt = nil
      return row
    }
    publish()
    return claimed
  }

  public func dueMessages(now: Int64) async throws -> [Message] {
    state.withLock { state in
      state.rows.filter { ($0.scheduledAt ?? .max) <= now }
        .sorted { ($0.scheduledAt ?? 0) < ($1.scheduledAt ?? 0) }
    }
  }

  public func observeNextScheduledAt() -> AsyncThrowingStream<Int64?, any Error> {
    next.stream()
  }

  public func reschedule(_ messageId: String, at: Int64) async throws -> Bool {
    change(messageId) {
      $0.scheduledAt = at
      $0.timestamp = at
    }
  }

  public func editText(_ messageId: String, text: String) async throws -> Bool {
    change(messageId) { $0.content = text }
  }

  public func cancel(_ messageId: String) async throws -> Bool {
    let found = state.withLock { state in
      guard let index = state.rows.firstIndex(where: { $0.id == messageId }) else { return false }
      state.rows.remove(at: index)
      return true
    }
    publish()
    return found
  }
}
