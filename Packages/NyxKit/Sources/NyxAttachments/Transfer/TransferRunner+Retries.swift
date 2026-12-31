import NyxDomain
import NyxPersistence

/// The retry machinery of a pass: how far along an item is, one step tried a few times, and
/// a permanent failure.
extension TransferRunner {
  /// How far along one item is stored: its step, and the bytes the host holds of it.
  struct Progress: Hashable {
    let id: CodeUnitKey
    let state: CodeUnitKey
    let bytes: Int64
  }

  /// How far along each item is stored.
  static func progressOf(_ items: [AttachmentRecord]) -> [Progress] {
    items.map {
      Progress(
        id: CodeUnitKey($0.id), state: CodeUnitKey($0.transferState), bytes: $0.transferredBytes)
    }
  }

  static func isOutgoing(_ item: AttachmentRecord) -> Bool {
    TransferStore.outgoingStates.contains { KotlinText.equals($0, item.transferState) }
  }

  enum Attempt {
    case success(AttachmentRecord)
    case permanent(TransferFailure)
    case transient(Int64)
    case stop(MessageOutcome)

    /// Ask again at once: no wait, and the try still counts toward `maxAttempts`.
    case again
  }

  enum Step {
    case done(AttachmentRecord)
    case stop(MessageOutcome)
  }

  /// Runs `attempt` until it succeeds, stops, or fails for good, which fails `messageId`. A
  /// transient failure waits the time it names, or a back-off that doubles from it, and tries
  /// again, at most `maxAttempts` times in one pass; then the message waits for the job's own
  /// back-off. `refresh` reloads the row before another try, false when it is gone.
  func withRetries(
    _ messageId: String,
    refresh: () async throws -> Bool = { true },
    _ attempt: () async throws -> Attempt
  ) async throws -> Step {
    var backOff: Int64 = 0
    for tried in 1...Self.maxAttempts {
      switch try await self.attempt(attempt) {
      case .success(let item):
        return .done(item)
      case .stop(let outcome):
        return .stop(outcome)
      case .again:
        if try await !refresh() { return .stop(.done) }
      case .permanent(let failure):
        try await fail(messageId, failure)
        return .stop(.done)
      case .transient(let afterMs):
        backOff = min(max(afterMs, backOff * 2), Self.maxBackOffMs)
        if tried < Self.maxAttempts {
          try await sleep(backOff)
          if try await !refresh() { return .stop(.done) }
        }
      }
    }
    return .stop(.end(.retry(afterMs: backOff)))
  }

  /// A permanent failure of `messageId`: the message and its items fail by
  /// compare-and-set.
  func fail(_ messageId: String, _ failure: TransferFailure) async throws {
    let conversationId = try await store().message(messageId)?.conversationId
    if try await store().failMessage(messageId) {
      if let conversationId { note(conversationId) { $0.failed += 1 } }
      failures.record(messageId, failure)
      // The reason only: ids and sizes are the metadata this app keeps out of logs
      log.warning("Attachment message failed: \(failure.reason.rawValue)")
    }
  }

  /// Sets `cell` to `transform` of its value, in one step: Kotlin's `MutableStateFlow.update`.
  func update<Value: Sendable & Equatable>(
    _ cell: StateCell<Value>, _ transform: (Value) -> Value
  ) {
    while true {
      let current = cell.value
      if cell.compareAndSet(expected: current, newValue: transform(current)) { return }
    }
  }
}
