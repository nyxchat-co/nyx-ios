import NyxDomain
import os

/// An in-memory `NoteReminderRepository` whose `state` the test sets; changes reach
/// `observeState()` and the rows a `setReminder` or `clearFired` touched are recorded.
public final class FakeNoteReminderRepository: NoteReminderRepository {
  private let current = FakeValueStream(NoteReminderState(entries: [], mutedUntil: nil))
  private let refused = OSAllocatedUnfairLock(initialState: Set<String>())
  private let sets = OSAllocatedUnfairLock(initialState: [SetNoteReminderParams]())

  public init() {}

  public var value: NoteReminderState {
    get { current.value }
    set { current.set(newValue) }
  }

  /// The messages `setReminder` answers false for: gone, or not a note of the Note to self chat.
  public var refusing: Set<String> {
    get { refused.withLock { $0 } }
    set { refused.withLock { $0 = newValue } }
  }

  public var setCalls: [SetNoteReminderParams] { sets.withLock { $0 } }

  public func setReminder(_ messageId: String, _ reminder: NoteReminder?) async throws -> Bool {
    sets.withLock { $0.append(SetNoteReminderParams(messageId: messageId, reminder: reminder)) }
    if refusing.contains(messageId) { return false }
    var state = value
    state.entries.removeAll { $0.messageId == messageId }
    if let reminder {
      state.entries.append(
        NoteReminderEntry(messageId: messageId, conversationId: "note", reminder: reminder))
    }
    value = state
    return true
  }

  public func clearFired(before now: Int64) async throws {
    var state = value
    state.entries.removeAll { $0.reminder.repeats == .none && $0.reminder.at <= now }
    if state != value { value = state }
  }

  public func state() async throws -> NoteReminderState { value }

  public func observeState() -> AsyncThrowingStream<NoteReminderState, any Error> {
    current.stream()
  }
}

/// A `NoteReminderScheduler` that keeps what it was last given.
public final class RecordingNoteReminderScheduler: NoteReminderScheduler {
  private struct State: Sendable {
    var scheduled: [ScheduledNoteReminder] = []
    var passes = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var scheduled: [ScheduledNoteReminder] { state.withLock { $0.scheduled } }
  public var passes: Int { state.withLock { $0.passes } }

  public func replaceAll(_ reminders: [ScheduledNoteReminder]) async {
    state.withLock {
      $0.scheduled = reminders
      $0.passes += 1
    }
  }

  public func cancelAll() async {
    state.withLock { $0.scheduled = [] }
  }
}
