import Foundation
import NyxDomain
import NyxFoundation
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxL10n
@testable import NyxPush

/// Pins what a stored message, whistle message or connection shows outside the app
/// (`docs/protocols/push.md`, "What a woken app does"): one fixed text per kind and nothing else,
/// never while the app is in the foreground, one notification per kind, the kind its tap routes by,
/// and the text in the language the user picked in Nyx. Also pins how they are taken back: clearing
/// removes the notifications of the kinds it names and nothing else, and both a clear and a return
/// to the foreground make the next arrival alert again. The port of nyx-android's
/// `SystemIncomingNotifierTest`, over a notification center held in memory.
///
/// Android's alert that comes only once (`FLAG_ONLY_ALERT_ONCE`) is a notification that does not
/// alert here (`LocalNotification.alerts`), which `SystemUserNotificationCenterTests` maps to no
/// sound and a passive interruption. Android's blocked notifications are a denied authorization,
/// its missing permission one not determined yet, and its messages channel set to off the alerts
/// turned off. Not ported: `should post every kind on the messages channel`, since iOS has no
/// channels; `should open the chat list through MainActivity with the routing token` and `should
/// open the list that shows each kind`, whose routing the app's tap handling owns (S13), so here
/// only the kind the tap reads is pinned; and `should post the text in the language the platform
/// gives the app from API 33`, since iOS has one way to pick the app's language. The cases under
/// "iOS" pin the wake alerts the notification service extension posts and what clearing does to
/// them.
@Suite(.timeLimit(.minutes(1)))
final class SystemIncomingNotifierTests {
  static let minute: Duration = .seconds(60)

  /// The kinds an open socket stores; the neutral `.message` comes only from a wake.
  static let storedKinds: [NotificationKind] = [.chat, .whistle, .connection]

  private let folder = TemporaryFolder()
  private let center = FakeUserNotificationCenter()
  private let clock = ManualClock(wallMillis: 1_700_000_000_000)
  private let foreground = OSAllocatedUnfairLock(initialState: false)
  private let sink = RecordingLogSink()
  private let localizer: Localizer
  private let pushState: PushStateStore
  private let notifier: SystemIncomingNotifier

  init() throws {
    let defaults = try #require(UserDefaults(suiteName: "NyxPushTests.\(UUID().uuidString)"))
    localizer = Localizer(defaults: defaults, systemLanguages: { ["en-US"] })
    localizer.preferredLanguage = .english
    pushState = PushStateStore(baseDirectory: folder.url.appending(path: "group"))
    let foreground = foreground
    notifier = SystemIncomingNotifier(
      center: center, pushState: pushState, texts: WakeTexts(localizer: localizer),
      isInForeground: { foreground.withLock { $0 } }, clock: clock, log: sink.log(.push))
  }

  private var inForeground: Bool {
    get { foreground.withLock { $0 } }
    set { foreground.withLock { $0 = newValue } }
  }

  private func notify(_ kinds: [NotificationKind]) async {
    for kind in kinds { notifier.notifyIncoming(kind) }
    await notifier.idle()
  }

  private func posted(sourceLocation: SourceLocation = #_sourceLocation) throws
    -> LocalNotification
  {
    try center.posted(sourceLocation: sourceLocation)
  }

  @Test("should post New message for a chat")
  func chat() async throws {
    // When
    await notify([.chat])

    // Then
    #expect(try posted().body == "New message")
  }

  @Test("should post the text of a chat for a whistle, so the lock screen cannot tell them apart")
  func whistle() async throws {
    // When
    await notify([.whistle])

    // Then - the body is the chat's, and the kind that routes the tap is the whistle's
    let notification = try posted()
    #expect(notification.body == "New message")
    #expect(notification.kind == .whistle)
    #expect(!notification.body.localizedCaseInsensitiveContains("whistle"))
  }

  @Test("should post New connection for a connection")
  func connection() async throws {
    // When
    await notify([.connection])

    // Then
    #expect(try posted().body == "New connection")
  }

  @Test("should post nothing while the app is in the foreground")
  func nothingInForeground() async {
    // Given
    inForeground = true

    // When
    await notify(Self.storedKinds)

    // Then
    #expect(center.onScreen.isEmpty)
    #expect(center.settingsReads == 0)
  }

  @Test("should give each kind a notification of its own")
  func notificationPerKind() async {
    // When
    await notify(Self.storedKinds)

    // Then - three notifications and identifiers; the chat and the whistle share a thread
    let shown = center.shown
    #expect(shown.count == 3)
    #expect(Set(shown.map(\.identifier)).count == 3)
    #expect(Set(shown.map(\.threadIdentifier)).count == 2)
  }

  @Test("should keep one notification per kind however many arrive")
  func onePerKind() async {
    // When
    await notify([.chat, .chat, .chat])

    // Then
    #expect(center.onScreen.count == 1)
    #expect(center.added.count == 3)
  }

  @Test("should carry the fixed text and nothing that names a sender, a conversation or a count")
  func fixedTextOnly() async throws {
    // When
    await notify([.chat])

    // Then - the text, the kind's identifier and thread, and the kind; the request built from it
    // is pinned by SystemUserNotificationCenterTests
    #expect(
      try posted()
        == LocalNotification(
          identifier: "nyx.kind.chat", kind: .chat, body: "New message",
          threadIdentifier: "com.nyx.nyxchat.notification.chat", alerts: true))
  }

  @Test("should name the kind each notification announces, which its tap routes by")
  func kindForTap() async {
    // When - all three showing at once
    await notify(Self.storedKinds)

    // Then
    let kinds = Dictionary(uniqueKeysWithValues: center.shown.map { ($0.identifier, $0.kind) })
    #expect(
      kinds == [
        "nyx.kind.chat": .chat, "nyx.kind.whistle": .whistle, "nyx.kind.connection": .connection,
      ])
    #expect(
      center.shown.filter { $0.kind != .connection }.allSatisfy { $0.body == "New message" })
  }

  @Test("should alert once and update silently for thirty minutes")
  func alertOnceThenSilent() async throws {
    // Given
    await notify([.chat])
    #expect(try posted().alerts, "the first notification of a kind does not alert")

    // When - another chat message 29 minutes later, the notification still showing
    clock.advance(by: Self.minute * 29)
    await notify([.chat])

    // Then
    #expect(!(try posted().alerts), "re-alerted within 30 minutes")

    // When - and another 31 minutes after the first alert
    clock.advance(by: Self.minute * 2)
    await notify([.chat])

    // Then
    #expect(try posted().alerts, "no re-alert after 30 minutes")
  }

  @Test("should alert again once the earlier notification was dismissed")
  func alertAfterDismissal() async throws {
    // Given
    await notify([.chat])
    center.dismissAll()

    // When
    clock.advance(by: Self.minute)
    await notify([.chat])

    // Then
    #expect(try posted().alerts)
  }

  @Test("should count the thirty minutes per kind")
  func intervalPerKind() async throws {
    // Given
    await notify([.chat])

    // When
    clock.advance(by: Self.minute)
    await notify([.connection])

    // Then
    let connection = try #require(center.shown.first { $0.body == "New connection" })
    #expect(connection.alerts)
  }

  @Test("should post nothing without the notification permission")
  func nothingWithoutPermission() async {
    // Given - the user has not been asked yet
    center.settings = NotificationSettingsSnapshot(
      authorization: .notDetermined, alertsEnabled: true)

    // When
    await notify([.chat])

    // Then
    #expect(center.onScreen.isEmpty)
  }

  @Test("should post nothing while the user has notifications blocked")
  func nothingWhileBlocked() async {
    // Given
    center.settings = NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: false)

    // When
    await notify([.chat])

    // Then
    #expect(center.onScreen.isEmpty)
  }

  @Test("should take the three kind notifications off the screen when cleared")
  func clearAll() async {
    // Given
    await notify(Self.storedKinds)

    // When - the chat list is on screen
    notifier.clearIncoming()
    await notifier.idle()

    // Then
    #expect(center.onScreen.isEmpty)
  }

  @Test("should leave the whistle notification when the chat list clears its kinds")
  func chatListClear() async {
    // Given
    await notify(Self.storedKinds)

    // When - the Chats tab is on screen
    notifier.clearIncoming([.chat, .connection])
    await notifier.idle()

    // Then
    #expect(center.shown.map(\.kind) == [.whistle])
    #expect(center.shown.map(\.body) == ["New message"])
  }

  @Test("should leave the chat and connection notifications when the Whistles tab clears its kind")
  func whistlesClear() async {
    // Given
    await notify(Self.storedKinds)

    // When - the Whistles tab is on screen
    notifier.clearIncoming([.whistle])
    await notifier.idle()

    // Then
    #expect(Set(center.shown.map(\.kind)) == [.chat, .connection])
  }

  @Test("should keep the alert interval of a kind the clear left showing")
  func clearKeepsOtherIntervals() async throws {
    // Given - a whistle message alerted, and the user then opened the chat list
    await notify([.whistle])
    notifier.clearIncoming([.chat, .connection])

    // When - another whistle message five minutes later, its notification still showing
    clock.advance(by: Self.minute * 5)
    await notify([.whistle])

    // Then - the user has not seen the whistles yet, so the update stays silent as before
    #expect(!(try posted().alerts), "the chat list re-armed the whistle alert")
  }

  @Test("should leave the other notifications on screen alone when cleared")
  func clearLeavesOthers() async {
    // Given - another notification of the app beside a chat one
    await notify([.chat])
    center.deliverWakeAlert(.asSent, identifier: "other")

    // When
    notifier.clearIncoming()
    await notifier.idle()

    // Then
    #expect(center.onScreen.map(\.identifier) == ["other"])
  }

  @Test("should alert within thirty minutes once the notifications were cleared")
  func alertAfterClear() async throws {
    // Given - a chat message alerted, and the user then opened the chat list
    await notify([.chat])
    notifier.clearIncoming()

    // When - another chat message five minutes later
    clock.advance(by: Self.minute * 5)
    await notify([.chat])

    // Then
    #expect(try posted().alerts, "a new message after the chat list was seen did not alert")
  }

  @Test(
    "should alert within thirty minutes once the app was in the foreground, the notification still showing"
  )
  func alertAfterForeground() async throws {
    // Given - a chat message alerted; the user came back to the app on a conversation, not the
    // chat list, and left again
    await notify([.chat])
    notifier.forgetAlerts()
    await notifier.idle()
    #expect(center.onScreen.count == 1, "the return to the foreground took the notification away")

    // When - another chat message five minutes later
    clock.advance(by: Self.minute * 5)
    await notify([.chat])

    // Then
    #expect(try posted().alerts, "a new message after the user was in the app did not alert")
  }

  @Test("should post the text in the language picked in Nyx")
  func pickedLanguage() async throws {
    // Given - the system speaks English, and the user picked Srpski in Nyx
    await notify([.chat])
    #expect(try posted().body == "New message")
    localizer.preferredLanguage = .serbian

    // When - the next arrival, with no restart in between
    await notify([.chat])

    // Then
    #expect(try posted().body == "Nova poruka")
  }

  // MARK: - Push wakes

  @Test("should post each kind a wake carries, alerting, while the app is in the background")
  func wakeInBackground() async {
    // When
    notifier.notifyWake([.chat, .whistle])
    await notifier.idle()

    // Then
    let shown = center.shown
    #expect(Set(shown.map(\.kind)) == [.chat, .whistle])
    #expect(Set(shown.map(\.body)) == ["New message"])
    for notification in shown {
      #expect(notification.alerts)
    }
  }

  @Test("should post a wake silently while the app is in the foreground")
  func wakeInForeground() async throws {
    // Given
    inForeground = true

    // When
    notifier.notifyWake([.connection])
    await notifier.idle()

    // Then - posted, as the design's foreground row says, and silent
    let notification = try posted()
    #expect(notification.body == "New connection")
    #expect(!notification.alerts)
  }

  @Test("should post a late arrival without a sound, and nothing while the app is in front")
  func quietly() async throws {
    // Given
    inForeground = true
    notifier.notifyQuietly(.chat)
    await notifier.idle()
    #expect(center.onScreen.isEmpty)

    // When
    inForeground = false
    notifier.notifyQuietly(.chat)
    await notifier.idle()

    // Then
    let notification = try posted()
    #expect(notification.body == "New message")
    #expect(!notification.alerts)
  }

  @Test("should post New message, naming its kind for the chat list")
  func newMessage() async throws {
    // When
    notifier.notifyWake([.message])
    await notifier.idle()

    // Then
    let notification = try posted()
    #expect(notification.body == "New message")
    #expect(notification.kind == .message)
    #expect(notification.threadIdentifier == "com.nyx.nyxchat.notification.chat")
  }

  @Test("should give New message a notification of its own")
  func newMessageOwnNotification() async {
    // When
    await notify(Self.storedKinds)
    notifier.notifyWake([.message])
    await notifier.idle()

    // Then
    #expect(Set(center.shown.map(\.identifier)).count == 4)
  }

  @Test("should share one notification per kind between a wake and a stored arrival")
  func wakeSharesNotification() async {
    // When
    notifier.notifyWake([.chat])
    notifier.notifyIncoming(.chat)
    notifier.notifyWake([.chat])
    await notifier.idle()

    // Then
    #expect(center.onScreen.count == 1)
  }

  @Test("should re-alert a wake at most once in thirty minutes")
  func wakeRealert() async throws {
    // Given
    notifier.notifyWake([.whistle])
    await notifier.idle()

    // When - a duplicate wake five minutes later
    clock.advance(by: Self.minute * 5)
    notifier.notifyWake([.whistle])
    await notifier.idle()

    // Then - posted again, quietly
    #expect(center.added.count == 2)
    #expect(!(try posted().alerts))
  }

  @Test("should take New message out with the chat list's kinds")
  func clearNewMessage() async {
    // Given
    notifier.notifyWake([.message, .whistle])

    // When
    notifier.clearIncoming([.chat, .connection, .message])
    await notifier.idle()

    // Then
    #expect(center.shown.map(\.kind) == [.whistle])
  }

  @Test("should post no wake while the user has notifications blocked")
  func noWakeWhileBlocked() async {
    // Given
    center.settings = NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: false)

    // When
    notifier.notifyWake([.chat])
    await notifier.idle()

    // Then
    #expect(center.onScreen.isEmpty)
  }

  @Test("should show message wakes while notifications are allowed and their alerts are on")
  func canShowWakes() async {
    #expect(await notifier.canShowMessageWakes())
  }

  @Test("should not show message wakes while the user has notifications blocked")
  func cannotShowWhileBlocked() async {
    center.settings = NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: false)

    #expect(!(await notifier.canShowMessageWakes()))
  }

  @Test("should not show message wakes without the notification permission")
  func cannotShowWithoutPermission() async {
    center.settings = NotificationSettingsSnapshot(
      authorization: .notDetermined, alertsEnabled: true)

    #expect(!(await notifier.canShowMessageWakes()))
  }

  @Test("should not show message wakes while their alerts are turned off")
  func cannotShowWithAlertsOff() async {
    // Given - the user turned the alerts off in the app's notification settings
    center.settings = NotificationSettingsSnapshot(authorization: .authorized, alertsEnabled: false)

    // Then
    #expect(!(await notifier.canShowMessageWakes()))
  }

  // MARK: - iOS

  @Test("should post a stored arrival while notifications are provisional")
  func provisional() async throws {
    // Given
    center.settings = NotificationSettingsSnapshot(authorization: .provisional, alertsEnabled: true)

    // When
    await notify([.chat])

    // Then
    #expect(try posted().body == "New message")
  }

  @Test(
    "should give each kind its fixed identifier, and a chat, a whistle and an unreadable wake one thread"
  )
  func identifiersAndThreads() {
    let expected: [(NotificationKind, String, String)] = [
      (.chat, "nyx.kind.chat", "com.nyx.nyxchat.notification.chat"),
      (.whistle, "nyx.kind.whistle", "com.nyx.nyxchat.notification.chat"),
      (.connection, "nyx.kind.connection", "com.nyx.nyxchat.notification.connection"),
      (.message, "nyx.kind.message", "com.nyx.nyxchat.notification.chat"),
    ]
    for (kind, identifier, thread) in expected {
      #expect(SystemIncomingNotifier.identifier(for: kind) == identifier)
      #expect(SystemIncomingNotifier.threadIdentifier(for: kind) == thread)
    }
  }

  @Test("should take the cleared kinds off the kinds the last wake alert recorded")
  func clearUpdatesPushState() async throws {
    // Given - the extension recorded a wake alert of a chat and a whistle
    try pushState.update { state in
      var next = state
      next.kindsShown = [.chat, .whistle]
      return next
    }

    // When - the chat list is on screen
    notifier.clearIncoming([.chat, .connection, .message])
    await notifier.idle()

    // Then - the next wake alert drops the chat
    #expect(pushState.read().kindsShown == [.whistle])
  }

  @Test(
    "should take a wake alert of cleared kinds only off the screen, and keep one that shows another"
  )
  func clearWakeAlerts() async throws {
    // Given - two wake alerts the extension recorded and delivered
    try pushState.update { state in
      var next = state
      next.kindsShown = [.chat, .connection, .whistle]
      return next
    }
    center.deliverWakeAlert(.kinds([.chat, .connection]), identifier: "wake-chat")
    center.deliverWakeAlert(.kinds([.chat, .whistle]), identifier: "wake-mixed")

    // When - the chat list is on screen
    notifier.clearIncoming([.chat, .connection, .message])
    await notifier.idle()

    // Then
    #expect(center.onScreen.map(\.identifier) == ["wake-mixed"])

    // When - the tab of the other kind is on screen too
    notifier.clearIncoming([.whistle])
    await notifier.idle()

    // Then
    #expect(center.onScreen.isEmpty)
  }

  @Test("should log only the type of an error the center throws, and go on")
  func addFailure() async throws {
    // Given
    center.addFailure = TestFailure("did:peer:2.secret")

    // When
    await notify([.chat])
    center.addFailure = nil
    await notify([.whistle])

    // Then
    #expect(sink.messages(at: .warning) == ["Notification not posted: TestFailure"])
    #expect(try posted().kind == .whistle)
  }

  @Test("should run the calls in the order they were made")
  func order() async {
    // When - a post, its clear, and a post again, without waiting in between
    notifier.notifyIncoming(.chat)
    notifier.clearIncoming([.chat])
    notifier.notifyIncoming(.whistle)
    await notifier.idle()

    // Then
    #expect(center.shown.map(\.kind) == [.whistle])
    #expect(center.added.map(\.kind) == [.chat, .whistle])
  }

  // MARK: - Missed calls, taken back by call

  private static let missedID = SystemIncomingNotifier.identifier(for: .missedCall)

  private var isMissedShown: Bool {
    center.onScreen.contains { $0.identifier == Self.missedID }
  }

  private func missed(_ callIDs: String?...) async {
    for callID in callIDs { notifier.notifyMissed(.missedCall, callID: callID) }
    await notifier.idle()
  }

  private func withdraw(_ callIDs: String...) async {
    for callID in callIDs { notifier.withdrawMissed(.missedCall, callID: callID) }
    await notifier.idle()
  }

  @Test("a missed call's notification goes once every call it stands for is withdrawn")
  func withdrawnByCall() async {
    await missed("a", "b")

    await withdraw("a", "other")
    #expect(isMissedShown)
    await withdraw("b")
    #expect(!isMissedShown)
  }

  /// How a notification comes to stand for a call that nothing can name.
  enum Unnamed: CaseIterable {
    case noCallID, pushWake, shownBeforeThisRun
  }

  @Test(
    "a notification that stands for a call nothing names stays",
    arguments: Unnamed.allCases)
  func staysForAnUnnamedCall(_ from: Unnamed) async throws {
    switch from {
    case .noCallID: await missed(nil)
    case .pushWake:
      notifier.notifyWake([.missedCall])
      await notifier.idle()
    case .shownBeforeThisRun:
      try await center.add(
        LocalNotification(
          identifier: Self.missedID, kind: .missedCall, body: "Missed call",
          threadIdentifier: "t", alerts: true))
    }

    await missed("a")
    await withdraw("a")

    #expect(isMissedShown)
  }

  @Test("one swiped away or cleared stands for nothing any more", arguments: [true, false])
  func forgottenOnceGone(swiped: Bool) async {
    await missed(nil, "a")
    if swiped {
      center.dismissAll()
    } else {
      notifier.clearIncoming([.missedCall])
    }

    await missed("b")
    await withdraw("b")

    #expect(!isMissedShown)
  }

  @Test("withdrawing leaves the extension's wake alert on screen")
  func leavesTheWakeAlert() async {
    center.deliverWakeAlert(
      .kinds([.missedCall], unrecorded: []), identifier: "wake-alert")

    await missed("a")
    await withdraw("a")

    #expect(center.onScreen.map(\.identifier) == ["wake-alert"])
  }

  @Test("a notification the caller posts is withdrawn behind it, in the order of the calls")
  func postedByTheCaller() async {
    let center = center
    notifier.postMissed(.missedCall, callID: "a") {
      await Task.yield()
      try? await center.add(
        LocalNotification(
          identifier: Self.missedID, kind: .missedCall, body: "Missed call",
          threadIdentifier: "t", alerts: true))
    }
    notifier.withdrawMissed(.missedCall, callID: "a")
    await notifier.idle()

    #expect(center.added.map(\.identifier) == [Self.missedID])
    #expect(!isMissedShown)
  }
}
