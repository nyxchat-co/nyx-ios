import NyxFoundation
import os

/// Sends the scheduled messages whose time has come, oldest time first, each through the normal
/// send path (`ScheduledMessageRepository.sendScheduled(_:at:)`): nyx-android's
/// `SendDueScheduledMessagesUseCase`. It runs when the session opens, when the timer of
/// `RunScheduledSendUseCase` goes off and each time the app comes to the foreground, and each of
/// them may find nothing to do.
///
/// **The session gate.** A pass checks `checkSessionUsable()` before it reaches the repository, so
/// a session that is not open touches neither SQLCipher nor Navia, sends nothing and leaves every
/// row as it is for the next unlock.
///
/// **Several chats.** Rows of more than one chat are told to `spread` before any is sent, which at
/// Maximum keeps their mailboxes from being written together.
///
/// **Order.** The due rows go one at a time in the order of their times, and each is stamped one
/// millisecond after the one before, so the chat reads in the order they were scheduled to leave.
/// The chat timer is read by the send, so the lifetime a message carries is the chat's setting at
/// send time, not the one of the day it was scheduled.
///
/// One pass at a time; the claim of a row is a compare-and-set, so a "Send now" that races a pass
/// sends it once.
public final class SendDueScheduledMessagesUseCase: Sendable {
  private let session: any SessionUsableCheck
  private let scheduled: @Sendable () throws -> any ScheduledMessageRepository
  private let clock: any NyxClock
  private let spread: @Sendable ([String]) async -> Void

  private let lock = AsyncLock()

  /// The stamp the last claim took, so the next one is later whatever the clock says.
  private let lastStamp = OSAllocatedUnfairLock(initialState: Int64(0))

  public init(
    session: any SessionUsableCheck,
    scheduled: @escaping @Sendable () throws -> any ScheduledMessageRepository,
    clock: any NyxClock = SystemClock(),
    spread: @escaping @Sendable ([String]) async -> Void
  ) {
    self.session = session
    self.scheduled = scheduled
    self.clock = clock
    self.spread = spread
  }

  /// Runs one pass.
  ///
  /// - Returns: how many messages it claimed, or nil when the session was not usable and nothing
  ///   was touched.
  @discardableResult
  public func callAsFunction() async throws -> Int? {
    if !session.checkSessionUsable() { return nil }
    return try await lock.withLock {
      let repository = try scheduled()
      var claimed = 0
      let due = try await repository.dueMessages(now: clock.currentTimeMillis)
      let chats = due.map(\.conversationId).reduce(into: [String]()) { chats, id in
        if !chats.contains(id) { chats.append(id) }
      }
      if chats.count > 1 { await spread(chats) }
      for message in due {
        if !session.checkSessionUsable() { break }
        // Released, not sent by hand now: its attachments take turns where an account is held
        let released = try await SendsInTurn.$active.withValue(true) {
          try await sent(repository, message.id)
        }
        if released { claimed += 1 }
      }
      return claimed
    }
  }

  /// Sends `messageId` now, whatever its time ("Send now"), under the same lock and stamps.
  ///
  /// - Returns: whether this call claimed it; false when it was sent or deleted meanwhile, or the
  ///   session is not usable.
  public func sendNow(_ messageId: String) async throws -> Bool {
    if !session.checkSessionUsable() { return false }
    return try await lock.withLock { try await sent(scheduled(), messageId) }
  }

  /// Claims and sends `messageId`.
  private func sent(_ repository: any ScheduledMessageRepository, _ messageId: String)
    async throws -> Bool
  {
    try await repository.sendScheduled(messageId, at: nextStamp()) != nil
  }

  private func nextStamp() -> Int64 {
    lastStamp.withLock { last in
      last = max(clock.currentTimeMillis, last + 1)
      return last
    }
  }
}
