import NyxFoundation

/// Sends the control frames the outbox owes: after an authenticated connection has held, when a
/// ratchet session arrives (a frame that found none waits for it), and right after the user
/// changes a chat's timer. A failure is logged and ends the pass; the rows stay owed and the next
/// trigger tries again.
public final class FlushControlOutboxUseCase: Sendable {
  private let repository: any ControlOutboxRepository
  private let unlinks: any UnlinkRetry
  private let log: NyxLog

  public convenience init(
    repository: any ControlOutboxRepository, unlinks: any UnlinkRetry = NoUnlinkRetry()
  ) {
    self.init(repository: repository, unlinks: unlinks, log: NyxLog(.chat))
  }

  init(
    repository: any ControlOutboxRepository, unlinks: any UnlinkRetry = NoUnlinkRetry(), log: NyxLog
  ) {
    self.repository = repository
    self.unlinks = unlinks
    self.log = log
  }

  /// Runs one pass. Only a cancellation comes out.
  @discardableResult
  public func callAsFunction() async throws -> ControlFlushSummary {
    try await run { try await $0.flush() }
  }

  /// The pass behind what the person just did in the chat `key`: a conversation id, or our DID of
  /// a chat that is gone (`ControlOutboxRepository.flush(actedIn:)`).
  @discardableResult
  public func callAsFunction(actedIn key: String) async throws -> ControlFlushSummary {
    try await run { try await $0.flush(actedIn: key) }
  }

  /// The pass of a connection that has just come up, which also sends what is owed to the
  /// account's other devices, and tells a removed device again to leave.
  @discardableResult
  public func atConnect() async throws -> ControlFlushSummary {
    let summary = try await run { try await $0.flushAtConnect() }
    await unlinks.run()
    return summary
  }

  /// The pass of the mailbox `did`, whose link authenticated at `authenticatedAt` (epoch ms): what
  /// was owed from it by then goes on that link, and behind it the sync items of the same link.
  @discardableResult
  public func fromMailbox(_ did: String, authenticatedAt: Int64) async throws
    -> ControlFlushSummary
  {
    try await run { try await $0.flush(from: did, authenticatedAt: authenticatedAt) }
  }

  /// The pass of a session that arrived on a mailbox of its own: what waited for it goes on that
  /// mailbox's link.
  @discardableResult
  public func sessionReady(_ pair: RatchetPair) async throws -> ControlFlushSummary {
    try await run { try await $0.flush(sessionOf: pair) }
  }

  private func run(_ pass: (any ControlOutboxRepository) async throws -> ControlFlushSummary)
    async throws -> ControlFlushSummary
  {
    do {
      return try await pass(repository)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: an error's message can carry identifiers.
      log.error("Control outbox flush failed: \(errorTypeName(error))")
      return ControlFlushSummary(sent: 0, dropped: 0, owed: 0)
    }
  }
}
