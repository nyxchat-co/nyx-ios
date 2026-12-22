import NyxPush
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// A tap on the notification of a reminder opens the chat of the note it names.
@MainActor
struct NoteReminderTapTests {
  let navigation = RecordingNavigationHandler()
  let handler: NotificationRouteHandler

  init() {
    handler = NotificationRouteHandler(navigationHandler: navigation)
  }

  private func tap(_ chat: String? = "note", _ message: String? = "n1") -> [AnyHashable: Any] {
    var userInfo: [AnyHashable: Any] = [:]
    userInfo[NoteReminderSchedulerImpl.conversationKey] = chat
    userInfo[NoteReminderSchedulerImpl.messageKey] = message
    return userInfo
  }

  @Test("a tap on the open app comes back to HOME and asks for the note")
  func running() {
    #expect(handler.handleReminder(tap(), appIsRunning: true))

    #expect(navigation.events == [.popUpTo(route: Destinations.home, inclusive: false)])
    #expect(handler.takeReminderRequest() == .init(conversationId: "note", messageId: "n1"))
    #expect(handler.takeReminderRequest() == nil)
  }

  @Test("a tap that started the app pops nothing: the note waits past the PIN")
  func starting() {
    #expect(handler.handleReminder(tap(), appIsRunning: false))

    #expect(navigation.events.isEmpty)
    #expect(handler.takeReminderRequest() != nil)
  }

  @Test("a tap that names no note is a plain launch")
  func forged() {
    #expect(!handler.handleReminder(tap(nil, "n1"), appIsRunning: true))
    #expect(!handler.handleReminder(tap("note", nil), appIsRunning: true))
    #expect(!handler.handleReminder([NoteReminderSchedulerImpl.messageKey: 7], appIsRunning: true))

    #expect(navigation.events.isEmpty)
    #expect(handler.takeReminderRequest() == nil)
  }
}
