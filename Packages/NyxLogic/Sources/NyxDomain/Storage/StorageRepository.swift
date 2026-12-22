/// What Nyx stores on this phone, and what the user can take off it: nyx-android's
/// `StorageRepository`. Everything here is local: nothing is sent to a peer or to the mediator,
/// and peers keep their own copies.
public protocol StorageRepository: Sendable {
  func totals() async throws -> StorageTotals

  /// Every chat that holds a message or a media file, the biggest media first.
  func chatUsages() async throws -> [ChatStorageUsage]

  func chatUsage(conversationId: String) async throws -> ChatStorageUsage?

  /// Deletes the local files of the finished items of messages older than `olderThan` (of one
  /// chat when `conversationId` is set) and keeps every message row. A received item the mediator
  /// still holds goes back to `REMOTE` with its blob key, so a tap downloads it again; every
  /// other one settles `EXPIRED`, which the bubble says is no longer available.
  func removeMedia(olderThan: Int64, conversationId: String?) async throws -> MediaRemoval

  /// Deletes the messages and the media of one chat from this phone; the conversation and the
  /// contact stay.
  func clearChat(conversationId: String) async throws -> ClearChatResult

  /// Removes media older than `olderThan` first, then the message rows older than it that nothing
  /// else needs.
  func autoDelete(olderThan: Int64) async throws -> AutoDeleteResult
}

/// What the file system says about the phone's main storage.
public protocol FreeSpaceSource: Sendable {
  func totalBytes() -> Int64

  func freeBytes() -> Int64
}

/// The settings of auto-delete and of the low-space banner.
public protocol StorageSettings: Sendable {
  func autoDeletePeriod() -> AutoDeletePeriod

  func setAutoDeletePeriod(_ period: AutoDeletePeriod)

  /// When the user last dismissed the low-space banner, or nil if never.
  func lowSpaceDismissedAt() -> Int64?

  func setLowSpaceDismissedAt(_ at: Int64)

  /// When an auto-delete pass last ran to the end, or nil if never.
  func lastAutoDeleteAt() -> Int64?

  func setLastAutoDeleteAt(_ at: Int64)
}

/// Schedules the daily auto-delete to match the settings, cancels it when the setting turned it
/// off, and plans the backup reminder again (`BackupReminderPlanning`): nyx-android's
/// `StorageWorkScheduler`, which also schedules the reminder's daily check.
public protocol StorageWorkScheduler: Sendable {
  func refresh()
}

/// Returns once the session is open: the PIN is in and Navia has opened. The start of the storage
/// work waits on it before the pass that is due, as the transfer layer runs its PIN work only
/// after the Navia initialise has succeeded (`AuthenticationStateManager`): the shell shows as
/// soon as the PIN is accepted, a frame or two before Navia is ready, and a pass that asked then
/// would find no session and not be asked again.
public protocol SessionOpenWaiting: Sendable {
  /// Returns at once when the session is open.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled before it is.
  func waitUntilSessionOpen() async throws
}
