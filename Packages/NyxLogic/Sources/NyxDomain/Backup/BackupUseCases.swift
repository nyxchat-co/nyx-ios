import NyxFoundation

/// Writes a passphrase-protected backup archive of this install to a sink.
///
/// Whistle threads are never part of it. The archive is the one that `BackupArchive.create`
/// writes. A finished backup is recorded as `last_backup_at`, for the backup reminder, and the
/// reminder is planned again; a failed, cancelled or undelivered one is not.
///
/// Android writes the user's file from the start, so a backup that is written is a backup that is
/// kept. iOS writes a file of its own and then offers it to the user, who may not save it:
/// `delivered` runs once the archive is complete and answers whether the file went where the user
/// chose, and a backup counts only when it does.
public struct CreateBackupUseCase: Sendable {
  private let archive: any BackupArchive
  private let reminder: any BackupReminderSettings
  private let clock: any NyxClock
  private let scheduler: any StorageWorkScheduler

  public init(
    archive: any BackupArchive, reminder: any BackupReminderSettings, clock: any NyxClock,
    scheduler: any StorageWorkScheduler
  ) {
    self.archive = archive
    self.reminder = reminder
    self.clock = clock
    self.scheduler = scheduler
  }

  public func callAsFunction(
    output: any ArchiveByteSink,
    passphrase: String,
    includeMedia: Bool,
    progress: @escaping @Sendable (BackupProgress) -> Void = { _ in },
    delivered: @escaping @Sendable () async -> Bool = { true }
  ) async -> BackupResult<BackupSummary> {
    let startedAt = clock.currentTimeMillis
    let result = await archive.create(
      output: output, source: .passphrase(passphrase), includeMedia: includeMedia,
      progress: progress)
    if case .success = result, await delivered() {
      reminder.setLastBackupAt(clock.currentTimeMillis)
      // A chat that moved while the archive was being written may be in it on its old DID
      if let outdatedAt = reminder.outdatedAt(), outdatedAt < startedAt {
        reminder.setOutdatedAt(nil)
      }
      scheduler.refresh()
    }
    return result
  }
}

/// Restores a passphrase-protected backup archive onto a fresh install, after the PIN is set. On
/// any failure nothing is left behind and the install does not count as set up: nyx-android's
/// `RestoreBackupUseCase`.
public struct RestoreBackupUseCase: Sendable {
  private let archive: any BackupArchive

  public init(archive: any BackupArchive) {
    self.archive = archive
  }

  public func callAsFunction(
    input: any ArchiveByteSource,
    passphrase: String,
    progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }
  ) async -> BackupResult<BackupSummary> {
    await archive.restore(input: input, source: .passphrase(passphrase), progress: progress)
  }
}

/// Restores the archive a paired old phone sends, with the session key of the pairing, onto a
/// fresh install after the PIN is set. On any failure nothing is left behind: nyx-android's
/// `RestoreFromTransferUseCase`.
///
/// The key stays the caller's: it wipes it once the call returns. The archive is handed a copy of
/// its bytes.
public struct RestoreFromTransferUseCase: Sendable {
  private let archive: any BackupArchive

  public init(archive: any BackupArchive) {
    self.archive = archive
  }

  public func callAsFunction(
    input: any ArchiveByteSource,
    key: SecretBytes,
    progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }
  ) async -> BackupResult<BackupSummary> {
    await archive.restore(
      input: input, source: .session(BackupKeySource.SessionKey(key.withUnsafeBytes { Array($0) })),
      progress: progress)
  }
}

/// Writes the archive, with media, to the stream of a paired new phone, keyed with the session key
/// of the pairing: nyx-android's `SendTransferArchiveUseCase`. The key stays the caller's: it
/// wipes it once the call returns.
public struct SendTransferArchiveUseCase: Sendable {
  private let archive: any BackupArchive

  public init(archive: any BackupArchive) {
    self.archive = archive
  }

  public func callAsFunction(
    output: any ArchiveByteSink,
    key: SecretBytes,
    progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }
  ) async -> BackupResult<BackupSummary> {
    await archive.create(
      output: output,
      source: .session(BackupKeySource.SessionKey(key.withUnsafeBytes { Array($0) })),
      includeMedia: true, progress: progress)
  }
}
