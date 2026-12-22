import NyxDomain
import NyxFoundation

/// `BackupArchive` that opens the session's database before it restores into it.
///
/// A restore during onboarding runs after the PIN is saved and before the session is
/// authenticated, and the database opens with the session (`SessionDatabaseLock`). Android's Room
/// opens on first use; here a read or a write before `openForSession()` throws
/// `NyxDatabaseError.closed`. Opening is idempotent, so a restore from Settings or after a login
/// goes through the same call. A backup file is written from the database too, so `create` opens it
/// the same way.
struct DatabaseOpeningBackupArchive: BackupArchive {
  let archive: any BackupArchive
  let openDatabase: @Sendable () async throws -> Void

  func create(
    output: any ArchiveByteSink, source: BackupKeySource, includeMedia: Bool,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary> {
    do {
      try await openDatabase()
    } catch {
      output.cancel()
      return .failed(.io(cause: errorTypeName(error)))
    }
    return await archive.create(
      output: output, source: source, includeMedia: includeMedia, progress: progress)
  }

  func restore(
    input: any ArchiveByteSource, source: BackupKeySource,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary> {
    do {
      try await openDatabase()
    } catch {
      input.cancel()
      return .failed(.io(cause: errorTypeName(error)))
    }
    return await archive.restore(input: input, source: source, progress: progress)
  }
}

/// `RestoreRecovery` that opens the session's database before it undoes an interrupted restore:
/// right after the PIN is saved, the database is not open yet.
struct DatabaseOpeningRestoreRecovery: RestoreRecovery {
  let recovery: any RestoreRecovery
  let openDatabase: @Sendable () async throws -> Void

  func isPending() -> Bool { recovery.isPending() }

  func recover() async throws {
    try await openDatabase()
    try await recovery.recover()
  }
}
