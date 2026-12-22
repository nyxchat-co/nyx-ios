import NyxFoundation

/// The parameters of `SetNoteReminderUseCase`: the note, and its reminder, nil to remove it.
public struct SetNoteReminderParams: Sendable, Hashable {
  public var messageId: String
  public var reminder: NoteReminder?

  public init(messageId: String, reminder: NoteReminder?) {
    self.messageId = messageId
    self.reminder = reminder
  }
}

public enum NoteReminderOutcome: Sendable, Hashable {
  case done
  /// The time is not ahead.
  case pastTime
  /// The note is gone, or is not one of the Note to self chat.
  case gone
}

/// Sets, replaces or removes the reminder of a note. The notification itself is the business of
/// `RunNoteRemindersUseCase`, which follows the stored reminders. The first reminder asks for the
/// notification permission through the same flow as the first transfer.
public struct SetNoteReminderUseCase: UseCase {
  private let reminders: any NoteReminderRepository
  private let requestNotificationPermission: RequestNotificationPermissionUseCase
  private let clock: any NyxClock

  public init(
    reminders: any NoteReminderRepository,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    clock: any NyxClock = SystemClock()
  ) {
    self.reminders = reminders
    self.requestNotificationPermission = requestNotificationPermission
    self.clock = clock
  }

  public func callAsFunction(_ params: SetNoteReminderParams) async throws -> NoteReminderOutcome {
    if let reminder = params.reminder,
      !ReminderRules.isAcceptable(at: reminder.at, now: clock.currentTimeMillis)
    {
      return .pastTime
    }
    guard try await reminders.setReminder(params.messageId, params.reminder) else { return .gone }
    if params.reminder != nil {
      _ = try? await requestNotificationPermission(.init(trigger: .firstReminder))
    }
    return .done
  }
}
