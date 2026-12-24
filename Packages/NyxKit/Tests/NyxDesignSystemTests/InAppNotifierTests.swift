import Foundation
import NyxL10n
import Testing

@testable import NyxDesignSystem

/// `InAppNotifier`: what the glass banner shows and for how long. The port of nyx-android's
/// `NoticeControllerTest`.
@MainActor
struct InAppNotifierTests {
  /// A clock the test moves: a sleep ends when `advance` reaches its time. `armed` waits for the
  /// notifier's timer task to have started its sleep, so `advance` counts from the right time.
  final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now = Duration.zero
    private var started = 0
    private var sleepers: [(until: Duration, resume: CheckedContinuation<Void, any Error>)] = []

    func sleep(for duration: Duration) async throws {
      try await withCheckedThrowingContinuation { continuation in
        lock.withLock {
          started += 1
          sleepers.append((now + duration, continuation))
        }
      }
    }

    /// Returns once `count` sleeps have started in all.
    func armed(_ count: Int) async {
      while lock.withLock({ started }) < count { await Task.yield() }
    }

    func advance(_ duration: Duration) {
      let due = lock.withLock {
        now += duration
        let due = sleepers.filter { $0.until <= now }
        sleepers.removeAll { $0.until <= now }
        return due
      }
      for sleeper in due { sleeper.resume.resume() }
    }
  }

  /// Yields to the main actor until `condition` holds; a timer that never fires fails the test.
  private func eventually(_ condition: () -> Bool) async {
    var turns = 0
    while !condition() {
      turns += 1
      if turns > 1_000_000 {
        Issue.record("the condition never held")
        return
      }
      await Task.yield()
    }
  }

  private let clock = ManualClock()
  private var announced = Announcements()

  final class Announcements: @unchecked Sendable {
    var texts: [String] = []
  }

  private func makeNotifier() -> InAppNotifier {
    let announcements = announced
    return InAppNotifier(
      sleep: { [clock] in try await clock.sleep(for: $0) },
      announce: { announcements.texts.append($0) })
  }

  private func notice(
    _ title: String = "Copied", tone: NoticeTone = .success, action: NoticeAction? = nil
  ) -> Notice {
    Notice(tone: tone, title: title, action: action)
  }

  @Test("a notice shows and goes after four seconds")
  func goesAfterFourSeconds() async {
    let notifier = makeNotifier()

    notifier.show(notice())
    await clock.armed(1)
    clock.advance(.milliseconds(3_999))
    #expect(notifier.current != nil)

    clock.advance(.milliseconds(1))
    await eventually { notifier.current == nil }
  }

  @Test("a notice with an action stays for six seconds")
  func actionExtendsTheTime() async {
    let notifier = makeNotifier()

    notifier.show(notice(action: NoticeAction(label: "Undo") {}))
    await clock.armed(1)
    clock.advance(.seconds(4))
    #expect(notifier.current != nil)

    clock.advance(.seconds(2))
    await eventually { notifier.current == nil }
  }

  @Test("a notice that reads the same collapses into the one on screen and restarts its clock")
  func duplicatesCollapse() async {
    let notifier = makeNotifier()
    notifier.show(notice())
    let first = notifier.current?.id
    await clock.armed(1)
    clock.advance(.seconds(3))

    notifier.show(notice())
    await clock.armed(2)

    #expect(notifier.current?.id == first)
    #expect(announced.texts == ["Copied"])
    clock.advance(.seconds(3))
    #expect(notifier.current != nil)
    clock.advance(.seconds(1))
    await eventually { notifier.current == nil }
  }

  @Test(
    "a different notice replaces the one on screen, and the same words in another tone are another")
  func differentNoticeReplaces() {
    let notifier = makeNotifier()

    notifier.show(notice("Copied"))
    let first = notifier.current?.id
    notifier.show(notice("Copied", tone: .error))

    #expect(notifier.current?.notice.tone == .error)
    #expect(notifier.current?.id != first)
    #expect(announced.texts == ["Copied", "\(L10n.string(.contentDescError)), Copied"])
  }

  @Test("a notice that waits for the person is back once a later one has gone")
  func lastingNoticeReturns() async {
    let notifier = makeNotifier()
    var putAway = 0
    notifier.show(Notice(tone: .info, title: "Unfinished", onDismiss: { putAway += 1 }))

    notifier.show(notice("Failed", tone: .error))
    await clock.armed(1)
    clock.advance(.seconds(4))
    await eventually { notifier.current?.notice.title == "Unfinished" }

    notifier.show(notice("Failed", tone: .error))
    notifier.putAway()
    #expect(notifier.current?.notice.title == "Unfinished")

    notifier.putAway()
    #expect(notifier.current == nil)
    #expect(putAway == 1)
  }

  @Test("an error waits for the end of a call, unless it is the app's own")
  func errorWaitsForCallEnd() {
    let notifier = makeNotifier()
    notifier.show(notice("Failed", tone: .error))

    notifier.isCallUp = true
    #expect(notifier.current == nil)
    notifier.show(notice("Copied"))
    #expect(notifier.current?.notice.title == "Copied")
    notifier.show(Notice(tone: .error, title: "Not counted", showsOverCalls: true))
    #expect(notifier.current?.notice.title == "Not counted")

    notifier.isCallUp = false
    #expect(notifier.current?.notice.title == "Failed")
  }

  @Test("an error older than its own time at the end of a call is dropped")
  func staleErrorIsDropped() async {
    let notifier = makeNotifier()
    notifier.isCallUp = true

    notifier.show(notice("Failed", tone: .error))
    await clock.armed(1)
    clock.advance(.seconds(4))
    await eventually { notifier.waiting == nil }
    notifier.isCallUp = false

    #expect(notifier.current == nil)
  }

  @Test("a touch holds the notice and the full time runs again after it")
  func touchHolds() async {
    let notifier = makeNotifier()
    notifier.show(notice())
    await clock.armed(1)
    clock.advance(.seconds(3))

    notifier.hold()
    clock.advance(.seconds(60))
    #expect(notifier.current != nil)

    notifier.release()
    await clock.armed(2)
    clock.advance(.milliseconds(3_999))
    #expect(notifier.current != nil)
    clock.advance(.milliseconds(1))
    await eventually { notifier.current == nil }
  }

  @Test("a swipe dismisses at once and a later notice shows normally")
  func swipeDismisses() async {
    let notifier = makeNotifier()
    notifier.show(notice())

    notifier.dismiss()
    #expect(notifier.current == nil)

    notifier.show(notice())
    await clock.armed(2)
    clock.advance(.seconds(4))
    await eventually { notifier.current == nil }
  }

  @Test("a notice for past the PIN goes with the lock and is dropped while locked")
  func pastPinOnly() {
    let notifier = makeNotifier()
    let named = Notice(tone: .success, title: "Ana was asked", isPastPinOnly: true)
    notifier.show(named)
    #expect(notifier.current != nil)

    notifier.isLocked = true
    #expect(notifier.current == nil)
    notifier.show(named)
    #expect(notifier.current == nil)
    #expect(announced.texts == ["Ana was asked"])

    notifier.show(notice("Link is not valid"))
    notifier.isLocked = true
    #expect(notifier.current?.notice.title == "Link is not valid")
  }

  @Test("tone follows the name of a string for the screens that know only its key")
  func toneFollowsTheName() {
    #expect(NoticeTone(messageKey: .errorUnableToOpenSettings) == .error)
    #expect(NoticeTone(messageKey: .chatLinkNoApp) == .error)
    #expect(NoticeTone(messageKey: .messageCopied) == .success)
    #expect(NoticeTone(messageKey: .forwardStarted) == .info)
  }
}
