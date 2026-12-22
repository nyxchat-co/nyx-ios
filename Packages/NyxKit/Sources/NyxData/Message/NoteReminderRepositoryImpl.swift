import NyxDomain
import NyxPersistence

/// `NoteReminderRepository` over the message store.
public final class NoteReminderRepositoryImpl: NoteReminderRepository {
  private let messageStore: MessageStore

  public init(messageStore: MessageStore) {
    self.messageStore = messageStore
  }

  public func setReminder(_ messageId: String, _ reminder: NoteReminder?) async throws -> Bool {
    try await messageStore.setReminder(
      messageId: messageId, remindAt: reminder?.at, repeat: reminder?.repeats.rawValue) > 0
  }

  public func clearFired(before now: Int64) async throws {
    try await messageStore.clearFiredReminders(before: now)
  }

  public func state() async throws -> NoteReminderState {
    Self.state(of: try await messageStore.getReminders())
  }

  public func observeState() -> AsyncThrowingStream<NoteReminderState, any Error> {
    mapStream(messageStore.observeReminders(), Self.state(of:))
  }

  /// A row whose repeat is not a wire name is left out: it has no reminder to fire.
  private static func state(of rows: ReminderRows) -> NoteReminderState {
    NoteReminderState(
      entries: rows.rows.compactMap { row in
        ReminderRepeat(rawValue: row.repeat).map {
          NoteReminderEntry(
            messageId: row.messageId, conversationId: row.conversationId,
            reminder: NoteReminder(at: row.remindAt, repeats: $0))
        }
      },
      mutedUntil: rows.mutedUntil, hidden: rows.hidden)
  }
}
