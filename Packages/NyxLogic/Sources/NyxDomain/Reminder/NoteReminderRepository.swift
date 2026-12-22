/// A reminder on a note, with where the note is.
public struct NoteReminderEntry: Sendable, Hashable {
  public var messageId: String
  public var conversationId: String
  public var reminder: NoteReminder

  public init(messageId: String, conversationId: String, reminder: NoteReminder) {
    self.messageId = messageId
    self.conversationId = conversationId
    self.reminder = reminder
  }
}

/// Every reminder on a live note, until when the Note to self chat is muted in the app, and
/// whether the chat is hidden.
public struct NoteReminderState: Sendable, Hashable {
  public var entries: [NoteReminderEntry]
  public var mutedUntil: Int64?
  public var hidden: Bool

  public init(entries: [NoteReminderEntry], mutedUntil: Int64?, hidden: Bool = false) {
    self.entries = entries
    self.mutedUntil = mutedUntil
    self.hidden = hidden
  }
}

/// The reminders on the notes of the Note to self chat, kept on the notes themselves.
public protocol NoteReminderRepository: Sendable {
  /// Sets, replaces or (with nil) removes the reminder of `messageId`.
  ///
  /// - Returns: false when the message is not a live note of the Note to self chat.
  func setReminder(_ messageId: String, _ reminder: NoteReminder?) async throws -> Bool

  /// Takes the reminder off every note that does not repeat and whose time is at or before `now`:
  /// it has fired.
  func clearFired(before now: Int64) async throws

  func state() async throws -> NoteReminderState

  /// The state now, then again whenever a reminder, a note or the chat's mute changes.
  func observeState() -> AsyncThrowingStream<NoteReminderState, any Error>
}

/// A reminder the system is asked to show.
public struct ScheduledNoteReminder: Sendable, Hashable {
  public var messageId: String
  public var conversationId: String
  public var plan: ReminderPlan
  /// The notification makes no sound: the chat is muted in the app when it fires.
  public var silent: Bool
  /// Which occurrence of a repeating reminder this is when the system cannot repeat it itself:
  /// 0 is the next one, the others follow it as one-time notifications.
  public var occurrence: Int
  /// Its time came less than the grace ago: the system fires it itself, so it is neither set
  /// again nor taken away.
  public var due: Bool

  public init(
    messageId: String, conversationId: String, plan: ReminderPlan, silent: Bool,
    occurrence: Int = 0, due: Bool = false
  ) {
    self.messageId = messageId
    self.conversationId = conversationId
    self.plan = plan
    self.silent = silent
    self.occurrence = occurrence
    self.due = due
  }
}

/// The system's local notifications for the reminders.
public protocol NoteReminderScheduler: Sendable {
  /// Makes the notifications waiting for their time exactly `reminders`: the ones of notes that
  /// are gone or changed are dropped, the others set again.
  func replaceAll(_ reminders: [ScheduledNoteReminder]) async

  /// Drops every waiting notification and every one on screen.
  func cancelAll() async
}
