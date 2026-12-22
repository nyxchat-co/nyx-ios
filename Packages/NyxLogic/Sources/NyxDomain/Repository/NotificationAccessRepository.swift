/// What the system lets the app show, and whether the app has asked for the notification
/// permission.
///
/// Nothing here opens a Navia or database key. The record of the request is kept out of backups,
/// so a restored or transferred install asks again.
public protocol NotificationAccessRepository: Sendable {
  /// The notification permission has not been decided yet, so asking would show the system
  /// dialog. Android: the runtime permission exists on this API level (33+) and is not granted
  /// yet.
  func isPermissionRequestNeeded() async throws -> Bool

  /// This install has shown the notification permission dialog before.
  func wasPermissionRequested() async throws -> Bool

  /// Records that this install has shown the notification permission dialog.
  func markPermissionRequested() async throws

  /// What the system lets the app show right now.
  func getAccess() async throws -> NotificationAccess
}
