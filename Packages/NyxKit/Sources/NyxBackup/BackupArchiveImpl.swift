import Foundation
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// `BackupArchive` over `BackupExporter` and `BackupImporter`; turns what they throw into typed
/// results.
///
/// A task that is cancelled while a call runs sets the flag the work loops read and wakes the
/// stream the work is blocked on (`ArchiveByteSource.cancel()`, `ArchiveByteSink.cancel()`); the
/// call then undoes what it wrote, as a failure does, and returns `BackupFailure.io`.
public final class BackupArchiveImpl: BackupArchive {
  private let exporter: BackupExporter
  private let importer: BackupImporter
  private let log: NyxLog

  /// The archive over the app's stores.
  ///
  /// - Parameters:
  ///   - stagingRoot: where a restore stages its media and keeps its journal; excluded from
  ///     backups.
  ///   - appVersionCode: the app's build number, written to the manifest.
  public convenience init(
    database: NyxDatabase,
    navia: NaviaManager,
    argon2: any Argon2Kdf,
    fileStore: AttachmentFileStore,
    preferences: SecurePreferences,
    themeMode: ThemeModeStore,
    privacyLevel: any PrivacyLevelHolder,
    raisingLevel: @escaping @Sendable (@Sendable () -> Void) async -> Void,
    userRepository: any UserRepository,
    onboarding: any OnboardingRepository,
    deviceEpoch: any DeviceEpochRepository,
    history: any RestoredHistory,
    stagingRoot: URL,
    appVersionCode: Int,
    clock: any NyxClock = SystemClock()
  ) {
    let backupDatabase = BackupDatabase(database: database)
    let crypto = BackupCrypto(argon2: argon2)
    let prefs = UserBackupPrefsStore(
      preferences: preferences, account: AccountStore(database: database), themeMode: themeMode,
      level: privacyLevel, raisingLevel: raisingLevel)
    let now: @Sendable () -> Int64 = { clock.currentTimeMillis }
    self.init(
      exporter: BackupExporter(
        database: backupDatabase, navia: navia, crypto: crypto, fileStore: fileStore, prefs: prefs,
        deviceEpoch: deviceEpoch, appVersionCode: appVersionCode, now: now),
      importer: BackupImporter(
        database: backupDatabase, navia: navia, crypto: crypto, fileStore: fileStore, prefs: prefs,
        userRepository: userRepository, onboarding: onboarding, deviceEpoch: deviceEpoch,
        marker: UserRestoreMarker(preferences: preferences), history: history,
        stagingRoot: stagingRoot, now: now))
  }

  init(exporter: BackupExporter, importer: BackupImporter, log: NyxLog = NyxLog(.backup)) {
    self.exporter = exporter
    self.importer = importer
    self.log = log
  }

  /// The recovery of an interrupted restore, over the same importer and flag.
  public var recovery: any RestoreRecovery {
    RestoreRecoveryImpl(importer: importer, marker: importer.restoreMarker)
  }

  public func create(
    output: any ArchiveByteSink,
    source: BackupKeySource,
    includeMedia: Bool,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary> {
    let cancel = CancelFlag()
    do {
      let summary = try await withTaskCancellationHandler {
        try await exporter.export(
          output: output, source: source, includeMedia: includeMedia, cancel: cancel,
          progress: progress)
      } onCancel: {
        cancel.cancel()
        output.cancel()
      }
      return .success(summary)
    } catch {
      // The type only: a message could carry a path or a value.
      log.warning("Backup failed: \(errorTypeName(error))")
      return .failed(.io(error))
    }
  }

  public func restore(
    input: any ArchiveByteSource,
    source: BackupKeySource,
    progress: @escaping @Sendable (BackupProgress) -> Void
  ) async -> BackupResult<BackupSummary> {
    let cancel = CancelFlag()
    do {
      let summary = try await withTaskCancellationHandler {
        try await importer.restore(input: input, source: source, cancel: cancel, progress: progress)
      } onCancel: {
        cancel.cancel()
        input.cancel()
      }
      return .success(summary)
    } catch let error as BackupException {
      log.warning("Restore failed: \(error.failure.caseName)")
      return .failed(error.failure)
    } catch {
      log.warning("Restore failed: \(errorTypeName(error))")
      return .failed(.io(error))
    }
  }
}

/// The snapshot that links a device, in memory: its scope holds no message and no media, so it is
/// small, and it goes over the link pair in chunks, not through a file.
extension BackupArchiveImpl: LinkArchive {
  public func createLink(key: [UInt8]) async -> BackupResult<Data> {
    let sink = MemoryArchiveSink()
    let cancel = CancelFlag()
    do {
      _ = try await withTaskCancellationHandler {
        try await exporter.export(
          output: sink, source: .session(BackupKeySource.SessionKey(key)), includeMedia: false,
          link: true, cancel: cancel, progress: { _ in })
      } onCancel: {
        cancel.cancel()
      }
      return .success(sink.bytes)
    } catch {
      log.warning("Link snapshot failed: \(errorTypeName(error))")
      return .failed(.io(error))
    }
  }

  public func restoreLink(_ archive: Data, key: [UInt8]) async -> BackupResult<BackupSummary> {
    let input = MemoryArchiveSource(archive)
    let cancel = CancelFlag()
    do {
      let summary = try await withTaskCancellationHandler {
        try await importer.restore(
          input: input, source: .session(BackupKeySource.SessionKey(key)), link: true,
          cancel: cancel, progress: { _ in })
      } onCancel: {
        cancel.cancel()
      }
      return .success(summary)
    } catch let error as BackupException {
      log.warning("Link restore failed: \(error.failure.caseName)")
      return .failed(error.failure)
    } catch {
      log.warning("Link restore failed: \(errorTypeName(error))")
      return .failed(.io(error))
    }
  }
}

/// The history a main device hands a linked one over the LAN: streamed like a phone-to-phone
/// archive, since it carries the messages and files.
extension BackupArchiveImpl {
  public func createHistory(output: any ArchiveByteSink, key: SecretBytes) async -> BackupResult<
    BackupSummary
  > {
    let cancel = CancelFlag()
    do {
      let summary = try await withTaskCancellationHandler {
        try await exporter.export(
          output: output,
          source: .session(BackupKeySource.SessionKey(key.withUnsafeBytes { Array($0) })),
          includeMedia: true, history: true, cancel: cancel, progress: { _ in })
      } onCancel: {
        cancel.cancel()
        output.cancel()
      }
      return .success(summary)
    } catch {
      log.warning("History export failed: \(errorTypeName(error))")
      return .failed(.io(error))
    }
  }

  public func restoreHistory(
    input: any ArchiveByteSource, key: SecretBytes, onTaken: @Sendable () -> Void
  ) async -> BackupResult<BackupSummary> {
    let cancel = CancelFlag()
    do {
      let summary = try await withTaskCancellationHandler {
        try await importer.restoreHistory(
          input: input,
          source: .session(BackupKeySource.SessionKey(key.withUnsafeBytes { Array($0) })),
          cancel: cancel, onTaken: onTaken, progress: { _ in })
      } onCancel: {
        cancel.cancel()
        input.cancel()
      }
      return .success(summary)
    } catch let error as BackupException {
      log.warning("History restore failed: \(error.failure.caseName)")
      return .failed(error.failure)
    } catch {
      log.warning("History restore failed: \(errorTypeName(error))")
      return .failed(.io(error))
    }
  }
}

/// An `ArchiveByteSink` that keeps what it is given.
final class MemoryArchiveSink: ArchiveByteSink {
  private let held = OSAllocatedUnfairLock(initialState: Data())

  var bytes: Data { held.withLock { $0 } }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    let chunk = Data(bytes)
    held.withLock { $0.append(chunk) }
  }

  func close() throws {}
}

/// An `ArchiveByteSource` over bytes already in memory.
final class MemoryArchiveSource: ArchiveByteSource {
  private let state: OSAllocatedUnfairLock<(data: Data, offset: Int)>

  init(_ data: Data) {
    state = OSAllocatedUnfairLock(initialState: (data, 0))
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    state.withLockUnchecked { state in
      let count = min(buffer.count, state.data.count - state.offset)
      if count <= 0 { return 0 }
      state.data.copyBytes(
        to: buffer.bindMemory(to: UInt8.self), from: state.offset..<state.offset + count)
      state.offset += count
      return count
    }
  }
}

/// `RestoreRecovery` over the archive's importer and its `restore_pending` flag. The port of
/// `RestoreRecoveryImpl`.
public final class RestoreRecoveryImpl: RestoreRecovery {
  private let importer: BackupImporter
  private let marker: any RestoreMarker

  init(importer: BackupImporter, marker: any RestoreMarker) {
    self.importer = importer
    self.marker = marker
  }

  /// Whether a restore's flag is set. A flag that cannot be read counts as set, so the recovery
  /// runs, and fails and tries again later if it still cannot read it, where a failed read must
  /// never pass for "nothing to undo".
  public func isPending() -> Bool {
    (try? marker.isPending()) ?? true
  }

  public func recover() async throws {
    try await importer.recoverInterruptedRestore()
  }
}

/// The rows of a chat made after linking, for the `contact` item.
extension BackupArchiveImpl: ContactRowSource {
  public func contactRow(of conversationId: String) async -> ContactRow? {
    do {
      return try await exporter.contactRow(of: conversationId)
    } catch {
      log.warning("A contact item could not be read: \(errorTypeName(error))")
      return nil
    }
  }

  public func file(_ rows: [ContactRow], fromMain: Bool) async -> [String] {
    do {
      return try await importer.fileContacts(rows, fromMain: fromMain)
    } catch {
      log.warning("A contact item could not be filed: \(errorTypeName(error))")
      return []
    }
  }
}
