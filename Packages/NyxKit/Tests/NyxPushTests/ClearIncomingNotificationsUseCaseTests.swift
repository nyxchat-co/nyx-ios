import NyxDomain
import NyxFoundation
import NyxPushCore
import NyxTestSupport
import Testing

@testable import NyxPush

/// Pins that clearing removes the notifications themselves, not only the memory of their alerts,
/// and only those of the kinds asked for (`docs/protocols/push.md`, "What a woken app does"),
/// through the app's clearer: nyx-android's `ClearIncomingNotificationsUseCaseTest` over
/// `SystemIncomingNotifier`. `NotificationUseCaseTests` pins the use case's call against a
/// recording clearer.
@Suite(.timeLimit(.minutes(1)))
struct ClearIncomingNotificationsUseCaseTests {
  @Test("should take the notifications of the given kinds off the screen")
  func clearsGivenKinds() async throws {
    // Given - a chat and a whistle on screen, each alerted
    let center = FakeUserNotificationCenter()
    let clock = ManualClock(wallMillis: 0)
    let notifier = SystemIncomingNotifier(
      center: center, pushState: nil, texts: WakeTexts(), isInForeground: { false },
      clock: clock, log: RecordingLogSink().log(.push))
    notifier.notifyIncoming(.chat)
    notifier.notifyIncoming(.whistle)

    // When
    ClearIncomingNotificationsUseCase(clearer: notifier)([.whistle])
    await notifier.idle()

    // Then - the whistle is gone, and the chat's alert interval is kept: no forgetAlerts()
    #expect(center.shown.map(\.kind) == [.chat])
    clock.advance(by: .seconds(60))
    notifier.notifyIncoming(.chat)
    await notifier.idle()
    #expect(!(try center.posted().alerts))
  }
}
