import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxDomain

/// A real `AuthenticationStateManager` and `NaviaInitializer` over the `NyxTestSupport` fakes, as
/// nyx-android's login and app lock tests build the real manager with its collaborators mocked at
/// their boundaries. Navia's initialise and close are `FakeNaviaRepository`'s, the disconnect and
/// the inbound wait `FakeWebSocketRepository`'s, and the one `AppLockCleanup` is
/// `RecordingAppLockCleanup`. The notification permission request needs no dialog, and the bound
/// of the close's inbound wait runs on a `TestClock` of its own.
@MainActor
final class SessionFixture {
  let naviaRepository = FakeNaviaRepository()
  let webSocketRepository = FakeWebSocketRepository()
  let cleanup = RecordingAppLockCleanup()
  let clearer = RecordingIncomingNotificationsClearer()
  let keyGate = KeyGate(log: RecordingLogSink().log(.keys))
  let databaseLock = RecordingDatabaseLock()
  let ticket = FakeSessionTicket()
  let naviaInitializer: NaviaInitializer
  let manager: AuthenticationStateManager

  init() {
    naviaInitializer = NaviaInitializer(
      naviaRepository: naviaRepository, log: RecordingLogSink().log(.navia))
    let disconnect = DisconnectWebSocketUseCase(
      webSocketRepository: webSocketRepository, receipts: RecordingDeliveredReceiptQueue(),
      log: RecordingLogSink().log(.websocket))
    let removePushRegistration = RemovePushRegistrationUseCase(
      repository: FakePushRegistrationRepository())
    let access = FakeNotificationAccessRepository()
    access.requestNeeded = false
    let cleanup = cleanup
    let attachmentTransfers = FakeAttachmentTransferRepository()
    manager = AuthenticationStateManager(
      naviaInitializer: naviaInitializer,
      disconnectWebSocketUseCase: { disconnect },
      removePushRegistration: { removePushRegistration },
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: access,
        pushAllowed: { true },
        prompter: RecordingNotificationPermissionPrompter()),
      clearIncomingNotifications: ClearIncomingNotificationsUseCase(clearer: clearer),
      appLockCleanups: { [cleanup] },
      attachmentTransfers: { attachmentTransfers },
      keyGate: keyGate,
      databaseLock: databaseLock,
      ticket: ticket,
      clock: TestClock(),
      log: RecordingLogSink().log(.lock)
    )
  }

  /// How many times the close took the mediator socket down.
  var disconnects: Int { webSocketRepository.calls.filter { $0 == .disconnect }.count }

  /// How many times the close closed Navia: `NaviaInitializer.cleanupOnLogout()`.
  var naviaCleanups: Int { naviaRepository.calls.filter { $0 == .close }.count }

  /// Opens a fully authenticated session the way a returning user does, in the foreground: setup
  /// is completed, the PIN's unlock loads the keys, the session starts, and the login's Navia initialise and notification
  /// permission request run to completion.
  func signIn(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    manager.setSetupCompletedState(true)
    keyGate.load(.testKeys())
    try await manager.onLoginSuccess()
    await settle(sourceLocation: sourceLocation)
    #expect(manager.isFullyAuthenticated(), sourceLocation: sourceLocation)
  }

  /// Waits until every job the manager launched has finished: a login's Navia initialise and
  /// notification permission request, and a lock's teardown with its cleanups and its close.
  func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
    let manager = manager
    #expect(
      await waitUntil { manager.runningJobCount == 0 }, "the manager's jobs did not finish",
      sourceLocation: sourceLocation)
  }
}
