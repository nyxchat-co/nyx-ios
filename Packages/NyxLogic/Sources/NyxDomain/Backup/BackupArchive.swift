/// The archive service the use cases call, so the domain does not know GRDB, Navia or the cipher:
/// the port of nyx-android's `BackupArchive`. A device-to-device transfer calls it directly with
/// `BackupKeySource.session` and the streams of a socket.
///
/// Both calls close the stream they are given when they are done, as the streaming AEAD needs its
/// last segment written; a caller that must keep the stream open wraps it so that `close()` only
/// flushes. `create` holds one database read transaction for its whole duration, so a slow sink (a
/// socket) keeps that snapshot open; the database stays readable and writable meanwhile.
/// `progress` is called from the thread doing the work.
///
/// Neither call throws: what went wrong is the `BackupFailure` of the result. Cancelling the task
/// that runs a call cancels the work, and the call then ends the way a failure does (a restore
/// undoes what it wrote) before it returns a failure for the caller, which has been cancelled
/// itself, to drop.
public protocol BackupArchive: Sendable {
  func create(
    output: any ArchiveByteSink,
    source: BackupKeySource,
    includeMedia: Bool,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary>

  func restore(
    input: any ArchiveByteSource,
    source: BackupKeySource,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary>
}
