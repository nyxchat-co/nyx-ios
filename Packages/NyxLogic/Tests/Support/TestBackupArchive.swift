import NyxDomain
import os

/// A `BackupArchive` that records what it was given and answers with `result`: the port of
/// nyx-android's `ui/backup/TestBackupArchive`.
///
/// Swift strings and arrays cannot be wiped, so there is no "key as it was before the caller wiped
/// it": `sessionKey` is the key as the archive was given it.
public final class TestBackupArchive: BackupArchive {
  public static let summary = BackupSummary(records: 3, rows: 2, mediaFiles: 0, bytes: 100)

  public static func failed(_ failure: BackupFailure) -> BackupResult<BackupSummary> {
    .failed(failure)
  }

  private struct State {
    var result: BackupResult<BackupSummary>
    var passphrase: String?
    var sessionKey: [UInt8]?
    var includeMedia: Bool?
    var calls = 0
    var onCall: @Sendable () async -> Void = {}
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(result: BackupResult<BackupSummary> = .success(TestBackupArchive.summary)) {
    state = OSAllocatedUnfairLock(initialState: State(result: result))
  }

  /// What both calls answer.
  public var result: BackupResult<BackupSummary> {
    get { state.withLock { $0.result } }
    set { state.withLock { $0.result = newValue } }
  }

  /// The passphrase of the last call that took one.
  public var passphrase: String? { state.withLock { $0.passphrase } }

  /// The session key of the last call that took one.
  public var sessionKey: [UInt8]? { state.withLock { $0.sessionKey } }

  /// The `includeMedia` of the last `create`.
  public var includeMedia: Bool? { state.withLock { $0.includeMedia } }

  /// How many calls were made, `create` and `restore` together.
  public var calls: Int { state.withLock { $0.calls } }

  /// Run inside each call, before it answers.
  public var onCall: @Sendable () async -> Void {
    get { state.withLock { $0.onCall } }
    set { state.withLock { $0.onCall = newValue } }
  }

  public func create(
    output: any ArchiveByteSink,
    source: BackupKeySource,
    includeMedia: Bool,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary> {
    state.withLock {
      $0.calls += 1
      $0.includeMedia = includeMedia
    }
    record(source)
    progress(BackupProgress(bytes: 100, records: 1))
    await onCall()
    return result
  }

  public func restore(
    input: any ArchiveByteSource,
    source: BackupKeySource,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary> {
    state.withLock { $0.calls += 1 }
    record(source)
    progress(BackupProgress(bytes: 100, records: 1))
    await onCall()
    return result
  }

  private func record(_ source: BackupKeySource) {
    state.withLock { state in
      switch source {
      case .passphrase(let passphrase): state.passphrase = passphrase
      case .session(let key): state.sessionKey = key.bytes
      }
    }
  }
}
