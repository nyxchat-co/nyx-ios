import Foundation
import NyxDomain
import NyxFoundation

/// `NotificationAccessRepository` over the system's notification settings and a marker file in
/// `notifications/` under the app's own `Library/Application Support`: the port of nyx-android's
/// `NotificationAccessRepositoryImpl`.
///
/// The marker records that this install showed the notification permission dialog. The
/// `notifications` directory is excluded from backups, so a restored or transferred install asks
/// again, as Android's no-backup directory does; reading it needs no key. The marker is written
/// with `completeUntilFirstUserAuthentication` protection, the class of Android's app-private
/// storage. Constructing this value touches no file and asks the system nothing.
///
/// iOS asks for the permission once per install: the dialog shows only while the user has not
/// decided (`notDetermined`), where Android's runtime permission can be asked for again until it
/// is granted. iOS has no permission for full-screen intents, so `getAccess()` never reports one
/// blocked.
public struct NotificationAccessRepositoryImpl: NotificationAccessRepository {
  static let notificationsDirectory = "notifications"
  static let requestedMarker = "post_notifications_requested"

  private let center: any UserNotificationCenter
  private let directory: URL

  /// The repository of `center`, with the marker under `baseDirectory`, the app's
  /// `Library/Application Support`: `baseDirectory/notifications/post_notifications_requested`.
  public init(center: any UserNotificationCenter, baseDirectory: URL) {
    self.center = center
    self.directory = baseDirectory.appending(
      path: Self.notificationsDirectory, directoryHint: .isDirectory)
  }

  private var markerURL: URL { directory.appending(path: Self.requestedMarker) }

  /// True while the user has not decided, so asking shows the system dialog.
  public func isPermissionRequestNeeded() async throws -> Bool {
    await center.settings().authorization == .notDetermined
  }

  public func wasPermissionRequested() async throws -> Bool {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(
      atPath: markerURL.path(percentEncoded: false), isDirectory: &isDirectory)
    return exists && !isDirectory.boolValue
  }

  /// - Throws: when the directory or the marker could not be written.
  public func markPermissionRequested() async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try directory.excludeFromBackup()
    try Data().write(to: markerURL, options: [.completeFileProtectionUntilFirstUserAuthentication])
  }

  /// Notifications allowed and their alerts on, as Android's are with the permission granted and
  /// notifications enabled; never a blocked full-screen intent.
  public func getAccess() async throws -> NotificationAccess {
    NotificationAccess(
      notificationsEnabled: await center.settings().showsNotifications,
      fullScreenIntentBlocked: false)
  }
}
