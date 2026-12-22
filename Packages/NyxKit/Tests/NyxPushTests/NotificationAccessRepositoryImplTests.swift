import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxPush

/// Pins the platform side of the notification permission flow and of what Settings says about
/// notifications (`docs/protocols/push.md`, "Registration"): the request is needed until the user
/// decided, the record that the dialog was shown lives in `notifications/` under the app's own
/// storage, which no backup carries, and no full-screen intent is ever reported blocked. The port
/// of nyx-android's `NotificationAccessRepositoryImplTest`.
///
/// Android's runtime permission exists from API 33 and can be asked for again until it is granted;
/// iOS asks once per install, so `should need the request on API 33 and later until the user
/// allows notifications` is ported as "until the user decided", and `should need no request below
/// API 33` has no counterpart. Neither have the four full-screen intent cases (`should offer the
/// full-screen setting ...`, `should not offer the full-screen setting ...` three times): iOS has
/// no full-screen intents, which the case under "iOS" pins.
@Suite(.timeLimit(.minutes(1)))
final class NotificationAccessRepositoryImplTests {
  private let folder = TemporaryFolder()
  private let center = FakeUserNotificationCenter()

  private var base: URL {
    folder.url.appending(path: "Application Support", directoryHint: .isDirectory)
  }

  private func repository() -> NotificationAccessRepositoryImpl {
    NotificationAccessRepositoryImpl(center: center, baseDirectory: base)
  }

  @Test("should need the request until the user decided")
  func requestNeededUntilDecided() async throws {
    // Given
    center.settings = NotificationSettingsSnapshot(
      authorization: .notDetermined, alertsEnabled: false)
    #expect(try await repository().isPermissionRequestNeeded())

    // When - the user allowed them, or did not
    for authorization in [
      NotificationSettingsSnapshot.Authorization.authorized, .denied, .provisional, .ephemeral,
    ] {
      center.settings = NotificationSettingsSnapshot(
        authorization: authorization, alertsEnabled: true)

      // Then
      #expect(!(try await repository().isPermissionRequestNeeded()), "\(authorization)")
    }
  }

  @Test("should remember the request across processes, in its directory that no backup carries")
  func remembersRequest() async throws {
    // Given
    #expect(!(try await repository().wasPermissionRequested()))

    // When
    try await repository().markPermissionRequested()

    // Then
    #expect(try await repository().wasPermissionRequested())
    #expect(folder.files(under: base) == ["notifications/post_notifications_requested"])
    let directory = try base.appending(path: "notifications").resourceValues(forKeys: [
      .isExcludedFromBackupKey
    ])
    #expect(directory.isExcludedFromBackup == true)
    let marker = base.appending(path: "notifications/post_notifications_requested")
    #expect(
      try marker.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        == .completeUntilFirstUserAuthentication)
  }

  @Test("should write nothing until the request is recorded")
  func writesNothing() async throws {
    // When
    _ = try await repository().wasPermissionRequested()
    _ = try await repository().isPermissionRequestNeeded()
    _ = try await repository().getAccess()

    // Then
    #expect(!exists(base))
  }

  @Test("should report notifications off without the permission")
  func offWithoutPermission() async throws {
    // Given
    center.settings = NotificationSettingsSnapshot(
      authorization: .notDetermined, alertsEnabled: false)

    // Then
    #expect(
      try await repository().getAccess()
        == NotificationAccess(notificationsEnabled: false, fullScreenIntentBlocked: false))
  }

  @Test("should report notifications on with the permission")
  func onWithPermission() async throws {
    // Given
    center.settings = NotificationSettingsSnapshot(authorization: .authorized, alertsEnabled: true)

    // Then
    #expect(try await repository().getAccess().notificationsEnabled)
  }

  @Test("should report notifications off while the user has them blocked")
  func offWhileBlocked() async throws {
    // Given - denied, or allowed with their alerts turned off
    for settings in [
      NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: true),
      NotificationSettingsSnapshot(authorization: .authorized, alertsEnabled: false),
    ] {
      center.settings = settings

      // Then
      #expect(!(try await repository().getAccess().notificationsEnabled), "\(settings)")
    }
  }

  // MARK: - iOS

  @Test("should never report a blocked full-screen intent")
  func noFullScreenIntent() async throws {
    for authorization in NotificationSettingsSnapshot.Authorization.allCases {
      center.settings = NotificationSettingsSnapshot(
        authorization: authorization, alertsEnabled: true)

      #expect(!(try await repository().getAccess().fullScreenIntentBlocked), "\(authorization)")
    }
  }

  @Test("should record the request again without failing")
  func markTwice() async throws {
    // When
    try await repository().markPermissionRequested()
    try await repository().markPermissionRequested()

    // Then
    #expect(try await repository().wasPermissionRequested())
  }
}
