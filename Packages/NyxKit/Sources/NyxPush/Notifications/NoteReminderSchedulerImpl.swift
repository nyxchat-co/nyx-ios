import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxPushCore

/// `NoteReminderScheduler` over the system's notifications. Nothing of it leaves the phone.
///
/// A reminder is one notification under an identifier made of its note's id, with the category of
/// the reminders and a thread of their own. Its text is fixed and never names the note: "Reminder",
/// and "Note to self" under it, in the app's language of the time it is set. Its `userInfo` holds
/// the ids of the note and its chat, which a tap opens; ids are opaque. While the chat is hidden no
/// reminder is set (`RunNoteRemindersUseCase`): an identifier and a time in the system's store
/// would show the hidden chat. It alerts with the default sound unless the reminder is silent, which is the chat muted in the app: then it shows without
/// a sound.
///
/// It reads what the user allows and never asks. Without permission nothing is set, and the next
/// pass after the user allows it sets them. The calls never throw.
public final class NoteReminderSchedulerImpl: NoteReminderScheduler, Sendable {
  /// The request identifier of the reminder on a note: this prefix and the note's id.
  static let identifierPrefix = "nyx.note-reminder."

  /// The category the tap is routed by.
  public static let categoryIdentifier = "com.nyx.nyxchat.note-reminder"

  /// The `userInfo` keys of the note and its chat.
  public static let messageKey = "nyx.reminder.message"
  public static let conversationKey = "nyx.reminder.chat"

  static let threadIdentifier = SystemIncomingNotifier.threadPrefix + "note-reminder"

  private let center: any UserNotificationCenter
  private let localizer: Localizer
  private let log: NyxLog

  public convenience init(center: any UserNotificationCenter, localizer: Localizer = .shared) {
    self.init(center: center, localizer: localizer, log: NyxLog(.push))
  }

  init(center: any UserNotificationCenter, localizer: Localizer, log: NyxLog) {
    self.center = center
    self.localizer = localizer
    self.log = log
  }

  public func replaceAll(_ reminders: [ScheduledNoteReminder]) async {
    let wanted = Set(reminders.map(Self.identifier(of:)))
    let stale = await ownIdentifiers(pending: true).filter { !wanted.contains($0) }
    if !stale.isEmpty { center.removePendingNotifications(withIdentifiers: stale) }
    guard await center.settings().showsNotifications else {
      center.removePendingNotifications(withIdentifiers: Array(wanted))
      return
    }
    // A reminder due is the system's to fire: set again, it would take the place of the one
    // about to show
    for reminder in reminders where !reminder.due {
      do {
        try await center.schedule(notification(for: reminder))
      } catch {
        // The type only: nothing of the note or its time
        log.warning("Note reminder not set: \(errorTypeName(error))")
      }
    }
  }

  public func cancelAll() async {
    let pending = await ownIdentifiers(pending: true)
    let shown = await ownIdentifiers(pending: false)
    let identifiers = pending + shown
    if !identifiers.isEmpty { center.removeNotifications(withIdentifiers: identifiers) }
  }

  /// The request of `reminder`: its note's, and for an occurrence after the next, numbered.
  static func identifier(of reminder: ScheduledNoteReminder) -> String {
    let base = identifierPrefix + reminder.messageId
    return reminder.occurrence == 0 ? base : base + "#\(reminder.occurrence)"
  }

  func notification(for reminder: ScheduledNoteReminder) -> ScheduledNotification {
    ScheduledNotification(
      identifier: Self.identifier(of: reminder),
      categoryIdentifier: Self.categoryIdentifier,
      threadIdentifier: Self.threadIdentifier,
      title: localizer.string(.noteReminderNotificationTitle),
      body: localizer.string(.noteToSelfTitle),
      fireDate: Date(timeIntervalSince1970: Double(reminder.plan.fireAt) / 1_000),
      alerts: !reminder.silent,
      userInfo: [
        Self.messageKey: reminder.messageId, Self.conversationKey: reminder.conversationId,
      ],
      repeats: reminder.plan.repeats)
  }

  private func ownIdentifiers(pending: Bool) async -> [String] {
    let all =
      pending
      ? await center.pendingIdentifiers()
      : await center.deliveredNotifications().map(\.identifier)
    return all.filter { $0.hasPrefix(Self.identifierPrefix) }
  }
}
