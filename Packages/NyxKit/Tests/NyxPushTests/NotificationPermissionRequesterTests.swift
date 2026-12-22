import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxPush

/// Pins what the permission dialog's answer does (`docs/protocols/push.md`, "Registration"): each
/// grant reaches `NotificationPermissionRequester.grants`, which `WebSocketInitializer` turns into
/// another pass of the push registration, and a denial reaches nothing. The port of nyx-android's
/// `NotificationPermissionRequesterTest`.
///
/// Android's `MainActivity` raises the dialog; iOS's requester raises it itself, once the app is in
/// the foreground. So `should keep a request apart from the answers` is ported for a request while
/// the app is not in the foreground, and the cases under "iOS" pin the dialog itself.
@Suite(.timeLimit(.minutes(1)))
final class NotificationPermissionRequesterTests {
  private let center = FakeUserNotificationCenter()
  private let visibility = FakeAppVisibility(visible: false)
  private let sink = RecordingLogSink()

  private func requester() -> NotificationPermissionRequester {
    NotificationPermissionRequester(center: center, visibility: visibility, log: sink.log(.push))
  }

  @Test("should hand on each grant and no denial")
  func grantsOnly() async {
    // Given - a reader that keeps every element, where the app's merges those it has not taken
    let requester = requester()
    let grants = requester.grants(bufferingPolicy: .unbounded)

    // When
    requester.onResult(false)
    requester.onResult(true)
    requester.onResult(false)
    requester.onResult(true)
    requester.finishGrants()

    // Then - every element the stream yields, which only grants reach
    var handedOn = 0
    for await _ in grants { handedOn += 1 }
    #expect(handedOn == 2)
    #expect(requester.grantCount == 2)
  }

  @Test("should keep a request apart from the answers")
  func requestApartFromAnswers() async {
    // Given
    let requester = requester()

    // When - a request, while the app is not in the foreground, so no answer yet
    requester.requestNotificationPermission()
    #expect(await waitUntil { visibility.readerCount == 1 })

    // Then
    #expect(requester.grantCount == 0)
    #expect(center.authorizationRequests == 0)
    #expect(requester.isRequestPending)
  }

  // MARK: - iOS

  @Test("should raise the dialog at once in the foreground, and hand on its grant")
  func dialogInForeground() async {
    // Given
    visibility.visible = true
    let requester = requester()
    var reader = requester.grants.makeAsyncIterator()

    // When
    requester.requestNotificationPermission()

    // Then
    #expect(await reader.next() != nil)
    #expect(center.authorizationRequests == 1)
    #expect(!requester.isRequestPending)
  }

  @Test("should raise the dialog at the next start, once for requests made before it")
  func dialogAtNextStart() async {
    // Given - two requests while the app is not in the foreground
    let requester = requester()
    var reader = requester.grants.makeAsyncIterator()
    requester.requestNotificationPermission()
    requester.requestNotificationPermission()
    #expect(await waitUntil { visibility.readerCount == 1 })

    // When
    visibility.visible = true
    visibility.emitStart()

    // Then
    #expect(await reader.next() != nil)
    #expect(center.authorizationRequests == 1)
    #expect(requester.grantCount == 1)
  }

  @Test("should hand on nothing when the user denies the dialog")
  func denied() async {
    // Given
    visibility.visible = true
    center.authorizationAnswer = .success(false)
    let requester = requester()

    // When
    requester.requestNotificationPermission()

    // Then
    #expect(await waitUntil { center.authorizationRequests == 1 && !requester.isRequestPending })
    #expect(requester.grantCount == 0)
    #expect(sink.messages(at: .warning).isEmpty)
  }

  @Test("should hand on nothing, and log only the error's type, when the dialog cannot be raised")
  func dialogFailed() async {
    // Given
    visibility.visible = true
    center.authorizationAnswer = .failure(TestFailure("did:peer:2.secret"))
    let requester = requester()

    // When
    requester.requestNotificationPermission()

    // Then
    #expect(await waitUntil { !sink.messages(at: .warning).isEmpty })
    #expect(sink.messages(at: .warning) == ["Notification permission not asked: TestFailure"])
    #expect(requester.grantCount == 0)
  }
}
