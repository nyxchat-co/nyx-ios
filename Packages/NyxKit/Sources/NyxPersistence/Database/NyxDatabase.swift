import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import os

/// Why `NyxDatabase` refused a connection or an access.
public enum NyxDatabaseError: Error, Equatable, Sendable {
  /// The connection's SQLite is not SQLCipher: `PRAGMA cipher_version` gave no version, so the
  /// file would be written in the clear.
  case notSQLCipher

  /// The passphrase is empty, which would leave the file unencrypted.
  case emptyPassphrase

  /// The database is closed and its passphrase wiped, so no new connection can be keyed.
  case closed

  /// A read or write reached a transaction of `DatabaseTransactionRunner` after it ended: from a
  /// task the transaction's block started and did not wait for.
  case transactionEnded
}

extension NyxDatabaseError: DatabaseRefusal {
  /// Only the closed database: the other cases are faults of the call.
  public var refusesSession: Bool { self == .closed }
  public var isDamage: Bool { false }
}

/// The app's encrypted database: nyx-android's `AppDatabase` as `data/local/di/DatabaseModule.kt`
/// builds it, over GRDB on SQLCipher, and its `SessionOpenHelper`.
///
/// A `NyxDatabase` is a stable handle that owns the lifetime of its pool. `openForSession()` opens
/// the pool with the passphrase of the key gate, and `closeForLock()` closes it and wipes the
/// passphrase, so no key stays in the database layer while the app is locked. The next
/// `openForSession()` opens it again on the same handle, so the stores built over the handle
/// outlive the lock; what a store held of the old pool does not exist, as a store asks the handle
/// for the pool on each call.
///
/// - **File:** `nyx_encrypted.db` (Android's name), with its `-wal` and `-shm`, in
///   `Library/Application Support/db` of the app's own container, never the app group's, so the
///   notification service extension cannot reach it and the app holds no lock on a shared file
///   while it is suspended. The directory is excluded from backups, as
///   Android's `data_extraction_rules.xml` excludes the database, and the directory and its files
///   have the file protection `completeUnlessOpen`: a file opened while the device was unlocked
///   stays readable after it locks, for the time the app keeps running in the background, and
///   none can be opened while it is locked.
/// - **Connections:** a `DatabasePool` in WAL mode, one writer and `readerCount` readers, every
///   one opened before the open returns (`openReaders(of:count:)`) and kept open until the
///   database closes (`persistentReadOnlyConnections`), since a connection opened while the device
///   is locked cannot open the protected file. The pool allows no more readers, so reads that
///   overlap beyond them wait for one instead of opening another. Foreign keys are on, as Room
///   turns them on for a schema that declares any.
/// - **Encryption:** every connection checks that its SQLite is SQLCipher, after GRDB's own check
///   of the same (`PRAGMA cipher_version` gives a version that is not empty, else
///   `NyxDatabaseError.notSQLCipher`), and is keyed with the passphrase from
///   `DatabasePassphraseProvider.openEncryptedDatabase(_:)`, behind the key gate. The database
///   keeps the passphrase while it is open, for a reader GRDB opens in place of one it discarded,
///   and wipes it on close (`DatabasePassphrase`).
/// - **Schema:** `AppDatabaseSchema.apply(to:)` leaves the file at `AppDatabaseSchema.version`
///   before the open returns: a new file gets the schema and an older one is migrated. A file this
///   build has no way to read, or that the passphrase does not open, makes the open throw and
///   stays as it was.
/// - **Damage:** a file that cannot be read because of damage is never deleted or made again.
///   The open throws `ChatsDamagedError`. A query of an open session that meets a damaged page
///   (`isDamage(_:)`) fails with `ChatsDamagedError` and is told once through the `onDamaged` of
///   `openForSession`; the session goes on, and what is on intact pages still reads, since the
///   readers are replaced: SQLCipher refuses every later read on the connection that met the page.
/// - **Lock:** `closeForLock()` ends every observation without an error, gives the transactions
///   that are running `transactionWait` to end and then aborts them, closes the pool and wipes the
///   passphrase. While the database is closed, every read and write throws
///   `NyxDatabaseError.closed` (where Android's query fails with `KeyGateClosedException`), and
///   `observe(_:)` gives a stream that has finished.
///
/// Reads and writes go through `read(_:)` and `write(_:)`, which join a transaction of
/// `GRDBTransactionRunner` running in the calling task, and observations through `observe(_:)`.
/// The stores in `Stores` (the chat and attachment stores, and the group and features stores) run
/// their SQL through them.
public final class NyxDatabase: Sendable, DatabaseLock {
  /// The database file's name.
  public static let fileName = "nyx_encrypted.db"

  /// The file protection of the database directory and its files.
  static let fileProtection = FileProtectionType.completeUnlessOpen

  /// The number of reader connections, GRDB's default `maximumReaderCount`: all opened by the
  /// open, and the most the pool may have.
  static let readerCount = 5

  /// How long `closeForLock()` waits for the transactions that are running before it aborts them:
  /// Android's `SessionOpenHelper` waits as long for the queries in flight.
  static let transactionWait = Duration.seconds(2)

  /// The database file.
  public let url: URL

  private let directory: URL
  private let passphraseProvider: any DatabasePassphraseProvider
  private let applySchema: @Sendable (DatabasePool) throws -> Void
  private let statementObserver: (@Sendable (String) -> Void)?
  private let clock: any Clock<Duration>
  private let log: NyxLog
  private let registry = ObservationRegistry()

  /// Serialises the opens and the teardown of the pool, which block.
  private let lifecycle = NSLock()

  private struct State {
    var pool: DatabasePool?
    var passphrase: DatabasePassphrase?
    var sessions: [ObjectIdentifier: TransactionSession] = [:]
    var drainWaiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    var nextWaiter: UInt64 = 0
    /// What the open session wants to hear once, and nobody before it is open or after it closes.
    var onDamaged: (@Sendable () -> Void)?
  }

  // The pool, the passphrase and the sessions are read and written under this lock only.
  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  /// A handle on the database in `directory`, `Library/Application Support/db` when nil, that is
  /// not open: `openForSession()` opens it. Touches no file and no key.
  public convenience init(passphraseProvider: any DatabasePassphraseProvider, directory: URL? = nil)
  {
    self.init(
      passphraseProvider: passphraseProvider,
      directory: directory
        ?? URL.applicationSupportDirectory.appending(path: "db", directoryHint: .isDirectory),
      applySchema: { try AppDatabaseSchema.apply(to: $0) }, statementObserver: nil,
      clock: ContinuousClock(), log: NyxLog(.persistence))
  }

  /// A handle with `applySchema`, the step that brings the file to its schema, `statementObserver`
  /// handed the SQL of every statement any of the connections runs, as it starts, `clock` that
  /// times the wait of `closeForLock()`, and `log`.
  init(
    passphraseProvider: any DatabasePassphraseProvider,
    directory: URL,
    applySchema: @escaping @Sendable (DatabasePool) throws -> Void,
    statementObserver: (@Sendable (String) -> Void)?,
    clock: any Clock<Duration>,
    log: NyxLog
  ) {
    self.passphraseProvider = passphraseProvider
    self.directory = directory
    self.applySchema = applySchema
    self.statementObserver = statementObserver
    self.clock = clock
    self.log = log
    url = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
  }

  deinit {
    state.withLock { $0.passphrase }?.wipe()
  }

  /// `Library/Application Support/db` of the app's container.
  ///
  /// - Throws: what `FileManager` throws when it cannot find Application Support.
  public static func defaultDirectory() throws -> URL {
    try FileManager.default
      .url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      )
      .appending(path: "db", directoryHint: .isDirectory)
  }

  /// Opens the database in `directory`, creating it, and the directory, when there is none.
  /// Blocks until the file has its schema and every reader is open. Call it while the device is
  /// unlocked: none of the files can be opened while it is locked.
  ///
  /// - Throws: `KeyGateClosedError` when the key gate is closed, before anything is created;
  ///   `NyxDatabaseError.notSQLCipher`, or GRDB's `DatabaseError` `SQLITE_MISUSE`, when SQLCipher
  ///   is not the SQLite in use; a GRDB `DatabaseError` when the file is not a database or the
  ///   passphrase does not open it (`SQLITE_NOTADB`), and `ChatsUnreadableError` when this build
  ///   has no way to read its schema version, both with the file left as it was; otherwise what
  ///   creating the directory, creating the schema or migrating to it throws.
  public static func open(
    passphraseProvider: any DatabasePassphraseProvider,
    directory: URL? = nil
  ) throws -> NyxDatabase {
    try open(
      passphraseProvider: passphraseProvider, directory: directory ?? defaultDirectory(),
      applySchema: { try AppDatabaseSchema.apply(to: $0) })
  }

  /// `open(passphraseProvider:directory:)` with `applySchema`, by default `AppDatabaseSchema`'s,
  /// as the step that brings the file to its schema, for the tests of an open that step fails, with
  /// `statementObserver`, when there is one, handed the SQL of every statement any of the
  /// connections runs, as it starts: the seam through which the tests count a store's reads. The
  /// SQL is the text the store wrote, with its parameters unfilled, so it carries no value.
  static func open(
    passphraseProvider: any DatabasePassphraseProvider,
    directory: URL,
    applySchema: @escaping @Sendable (DatabasePool) throws -> Void = {
      try AppDatabaseSchema.apply(to: $0)
    },
    statementObserver: (@Sendable (String) -> Void)? = nil,
    clock: any Clock<Duration> = ContinuousClock()
  ) throws -> NyxDatabase {
    let database = NyxDatabase(
      passphraseProvider: passphraseProvider, directory: directory, applySchema: applySchema,
      statementObserver: statementObserver, clock: clock, log: NyxLog(.persistence))
    try database.openNow()
    return database
  }

  // MARK: - Lifetime

  /// Opens the pool with the key gate's passphrase when it is not open; does nothing when it is.
  /// Blocks until the file has its schema and every reader is open, so it runs off the main actor.
  ///
  /// With `mustExist`, a file that is missing or empty is damage: the database of a phone that was
  /// set up is never replaced by a new one. `onDamaged`, when given, is called once, on any thread,
  /// when a later query meets a damaged page, and replaces the one given before; an open that gives
  /// none, such as a backup's, leaves the session's in place. It is set whether the database was
  /// open already or not.
  ///
  /// - Throws: `KeyGateClosedError` while the gate is closed, before anything is created;
  ///   otherwise what opening throws (`open(passphraseProvider:directory:)`). The database stays
  ///   closed then, and the next call opens it again.
  @concurrent
  public func openForSession(mustExist: Bool) async throws {
    try openNow(mustExist: mustExist)
  }

  @concurrent
  public func openForSession(
    mustExist: Bool = false, onDamaged: (@Sendable () -> Void)? = nil
  ) async throws {
    try openNow(mustExist: mustExist)
    if let onDamaged { state.withLock { $0.onDamaged = onDamaged } }
  }

  /// Whether `error` says a page failed its check or the file is no database. A wrong key says the
  /// same, which the vault rules out. A busy file, a full disk, low memory and a failed read are
  /// no damage: the file is fine, and the next try may work.
  static func isDamage(_ error: any Error) -> Bool {
    guard let error = error as? DatabaseError else { return false }
    return error.resultCode == .SQLITE_CORRUPT || error.resultCode == .SQLITE_NOTADB
  }

  private func openNow(mustExist: Bool = false) throws {
    do {
      if mustExist, state.withLock({ $0.pool }) == nil, fileIsMissing() {
        log.warning("The database file is missing or empty")
        throw ChatsDamagedError()
      }
      try openPool()
    } catch  where Self.isDamage(error) {
      log.warning("The database file is damaged: \(errorTypeName(error))")
      throw ChatsDamagedError()
    }
  }

  /// Whether there is no file, or an empty one. A file that cannot be looked at for another reason
  /// is not missing: the open says what is wrong with it.
  private func fileIsMissing() -> Bool {
    do {
      let attributes = try FileManager.default.attributesOfItem(
        atPath: url.path(percentEncoded: false))
      return (attributes[.size] as? Int) == 0
    } catch let error as CocoaError
      where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    {
      return true
    } catch {
      return false
    }
  }

  private func openPool() throws {
    try lifecycle.withLock {
      guard state.withLock({ $0.pool }) == nil else { return }
      try passphraseProvider.openEncryptedDatabase { secret in
        let passphrase = DatabasePassphrase(taking: secret)
        try Self.prepareDirectory(directory)
        let pool = try DatabasePool(
          path: url.path(percentEncoded: false),
          configuration: Self.configuration(passphrase, statementObserver: statementObserver))
        do {
          try applySchema(pool)
          try Self.protectFiles(of: url)
          try Self.openReaders(of: pool)
        } catch {
          try? pool.close()
          throw error
        }
        state.withLock { state in
          state.pool = pool
          state.passphrase = passphrase
        }
        registry.unlock()
      }
    }
  }

  /// Closes every connection, then wipes the passphrase. Waits for a transaction that is running.
  /// Every access afterwards throws. For a database that is done with; a session's lock is
  /// `closeForLock()`.
  ///
  /// - Throws: GRDB's `DatabaseError` when a connection cannot close; the database then stays
  ///   open, and keeps its passphrase.
  public func close() throws {
    try lifecycle.withLock {
      let (pool, passphrase) = state.withLock { ($0.pool, $0.passphrase) }
      try pool?.close()
      registry.lockAndFinishAll()
      state.withLock { state in
        state.pool = nil
        state.passphrase = nil
        state.onDamaged = nil
      }
      passphrase?.wipe()
    }
  }

  /// Ends the session's use of the database, in this order:
  ///
  /// 1. The database is locked: from here on every access throws `NyxDatabaseError.closed`, and
  ///    `observe(_:)` gives a stream that has finished.
  /// 2. Every observation ends without an error.
  /// 3. The transactions that are running get `transactionWait`, on this database's clock, to end;
  ///    one still running after it is aborted (`TransactionSession.abortForLock()`), and its
  ///    block's later `end` throws `NyxDatabaseError.closed` rather than waiting.
  /// 4. The pool closes, and a connection that fails to close is logged, not thrown.
  /// 5. The passphrase is wiped, whatever an earlier step did.
  ///
  /// Never throws, and may be called again: a closed database stays closed.
  @concurrent
  public func closeForLock() async {
    registry.lockAndFinishAll()
    await waitForTransactions()
    teardown()
  }

  /// Gives the running transactions `transactionWait` to end, then aborts the ones that have not.
  private func waitForTransactions() async {
    let clock = clock
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await self.sessionsEnded() }
      group.addTask { try? await clock.sleep(for: Self.transactionWait) }
      await group.next()
      group.cancelAll()
    }
    let remaining = state.withLock { Array($0.sessions.values) }
    if !remaining.isEmpty {
      log.warning("Aborting \(remaining.count) transaction(s) still open at the lock")
    }
    for session in remaining { session.abortForLock() }
  }

  /// Returns when no transaction is running, or when the task is cancelled.
  private func sessionsEnded() async {
    let id = state.withLock { state in
      state.nextWaiter += 1
      return state.nextWaiter
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
        let ready = state.withLock { state in
          if state.sessions.isEmpty || Task.isCancelled { return true }
          state.drainWaiters[id] = waiter
          return false
        }
        if ready { waiter.resume() }
      }
    } onCancel: {
      state.withLock { $0.drainWaiters.removeValue(forKey: id) }?.resume()
    }
  }

  /// Closes the pool and wipes the passphrase: each in its own step, so one that fails cannot keep
  /// the other from running.
  private func teardown() {
    lifecycle.withLock {
      let (pool, passphrase) = state.withLock { state in
        defer {
          state.pool = nil
          state.passphrase = nil
          state.onDamaged = nil
        }
        return (state.pool, state.passphrase)
      }
      do {
        try pool?.close()
      } catch {
        log.warning("Database pool not closed at the lock: \(errorTypeName(error))")
      }
      passphrase?.wipe()
    }
  }

  private func register(_ session: TransactionSession) throws {
    try state.withLock { state in
      // Checked under the same lock the lock's own pass over the sessions takes, so a transaction
      // is either known to the lock or refused by it
      guard !registry.isLocked else { throw NyxDatabaseError.closed }
      state.sessions[ObjectIdentifier(session)] = session
    }
  }

  private func sessionFinished(_ id: ObjectIdentifier) {
    let waiters: [CheckedContinuation<Void, Never>] = state.withLock { state in
      state.sessions[id] = nil
      guard state.sessions.isEmpty else { return [] }
      defer { state.drainWaiters = [:] }
      return Array(state.drainWaiters.values)
    }
    for waiter in waiters { waiter.resume() }
  }

  /// The open pool.
  ///
  /// - Throws: `NyxDatabaseError.closed` while the database is locked or not open.
  private func currentPool() throws -> DatabasePool {
    guard !registry.isLocked, let pool = state.withLock({ $0.pool }) else {
      throw NyxDatabaseError.closed
    }
    return pool
  }

  /// `error` as the lock leaves it: a connection the lock closed under a call that had already
  /// taken the pool fails in GRDB with `SQLITE_MISUSE`, which is `NyxDatabaseError.closed` here.
  /// Damage is `ChatsDamagedError`, and the first of it is told to the session. A full disk and a
  /// failed write are `StorageUnavailableError`, and a file another connection holds is
  /// `DatabaseBusyError`; a failed read is thrown as it is.
  ///
  /// With `writer`, the damage was met on the pool's writer, which SQLCipher then refuses every
  /// access on, as a reader: the pool is replaced.
  private func classified(_ error: any Error, writer: Bool = false) -> any Error {
    if registry.isLocked, let error = error as? DatabaseError, error.resultCode == .SQLITE_MISUSE {
      return NyxDatabaseError.closed
    }
    if Self.isDamage(error) {
      let (told, pool) = state.withLock { state in
        defer { state.onDamaged = nil }
        return (state.onDamaged, state.pool)
      }
      // The connection that met the page refuses every access after it, intact pages too
      pool?.invalidateReadOnlyConnections()
      if writer, let pool { replaceWriter(of: pool) }
      told?()
      return ChatsDamagedError()
    }
    if let error = error as? DatabaseError, Self.refusedWrites.contains(error.extendedResultCode) {
      return StorageUnavailableError()
    }
    if let error = error as? DatabaseError, error.resultCode == .SQLITE_BUSY {
      return DatabaseBusyError()
    }
    return error
  }

  /// What SQLite says when the storage takes no write. `SHMSIZE` is the WAL index that could not
  /// grow.
  private static let refusedWrites: [ResultCode] = [
    .SQLITE_FULL, .SQLITE_IOERR_WRITE, .SQLITE_IOERR_FSYNC, .SQLITE_IOERR_DIR_FSYNC,
    .SQLITE_IOERR_TRUNCATE, .SQLITE_IOERR_SHMSIZE,
  ]

  /// Opens a new pool in place of `poisoned`, whose writer met a damaged page. A call that already
  /// holds the old pool runs to its end on it; the streams of the old pool end quietly, and each
  /// starts again on the new one (`observe(_:)`).
  private func replaceWriter(of poisoned: DatabasePool) {
    lifecycle.withLock {
      let passphrase = state.withLock { $0.pool === poisoned ? $0.passphrase : nil }
      guard let passphrase, !registry.isLocked else { return }
      do {
        let fresh = try DatabasePool(
          path: url.path(percentEncoded: false),
          configuration: Self.configuration(passphrase, statementObserver: statementObserver))
        state.withLock { $0.pool = fresh }
      } catch {
        log.warning("The database writer could not be replaced: \(errorTypeName(error))")
        return
      }
      registry.finishAll()
    }
  }

  // MARK: - Access

  /// Runs `value` on a reader, or inside the transaction of `GRDBTransactionRunner` that the
  /// calling task runs in, which also sees what the transaction wrote so far.
  func read<T: Sendable>(_ value: @escaping @Sendable (Database) throws -> T) async throws -> T {
    if let session = currentSession {
      do {
        return try await session.perform(value)
      } catch {
        throw classified(error, writer: true)
      }
    }
    let pool = try currentPool()
    do {
      return try await pool.read(value)
    } catch {
      throw classified(error)
    }
  }

  /// Runs `updates` in a write transaction of its own, or inside the transaction of
  /// `GRDBTransactionRunner` that the calling task runs in. Inside one, `updates` is a nested
  /// transaction as a Room DAO write is on Android: when it throws, the whole transaction rolls
  /// back at its end, even if its block goes on.
  func write<T: Sendable>(
    _ updates: @escaping @Sendable (Database) throws -> T
  ) async throws -> T {
    if let session = currentSession {
      do {
        return try await session.perform(updates)
      } catch {
        session.markChildFailed()
        throw classified(error, writer: true)
      }
    }
    let pool = try currentPool()
    do {
      return try await pool.write(updates)
    } catch {
      throw classified(error, writer: true)
    }
  }

  /// Gives the disk back that deleted rows left in the file: `VACUUM` when the free pages hold at
  /// least `Self.vacuumThreshold` bytes, then a truncating checkpoint of the write-ahead log. The
  /// checkpoint runs even when the `VACUUM` fails, since a failed one can still leave a log to
  /// shrink, and the first failure is the one thrown. Runs outside a transaction, as both need.
  public func compact() async throws {
    let pool = try currentPool()
    do {
      try await Self.compact(
        vacuum: {
          try await pool.writeWithoutTransaction { db in
            let free = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
            let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0
            if free * pageSize >= Self.vacuumThreshold {
              try db.execute(sql: "VACUUM")
            }
          }
        },
        checkpoint: {
          _ = try await pool.writeWithoutTransaction { try $0.checkpoint(.truncate) }
        })
    } catch {
      throw classified(error, writer: true)
    }
  }

  /// `vacuum`, then `checkpoint` whether or not it threw. A checkpoint that finds a reader in the
  /// middle of a read fails with `SQLITE_BUSY` (the pool does not wait), so it is tried again
  /// `checkpointAttempts` times, `checkpointBackoff` apart.
  static func compact(
    vacuum: () async throws -> Void, checkpoint: () async throws -> Void
  ) async throws {
    var failure: (any Error)?
    do {
      try await vacuum()
    } catch {
      failure = error
    }
    for attempt in 1...checkpointAttempts {
      do {
        try await checkpoint()
        break
      } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY {
        if attempt == checkpointAttempts {
          failure = failure ?? error
        } else {
          try await Task.sleep(for: checkpointBackoff)
        }
      } catch {
        failure = failure ?? error
        break
      }
    }
    if let failure { throw failure }
  }

  static let checkpointAttempts = 5
  static let checkpointBackoff = Duration.milliseconds(50)

  /// What the write-ahead log is cut back to after a checkpoint: a `VACUUM` writes a whole copy of
  /// the database to it, and without a limit the file stays that large until the next truncating
  /// checkpoint. 4 MiB.
  static let journalSizeLimit = 4 * 1024 * 1024

  /// The free space in the file from which `compact()` rebuilds it: 512 KiB.
  static let vacuumThreshold = 512 * 1024

  /// The values `value` reads, as a stream: Room's `Flow` of a DAO query, on GRDB's
  /// `ValueObservation` (`StoreObservation`), the one observation every store's observing method
  /// goes through.
  ///
  /// An observation reads committed data on the readers and never joins a transaction of
  /// `GRDBTransactionRunner`, as a Room `Flow` runs its query again once the transaction that
  /// changed its tables has ended: a stream made inside one sees that transaction's writes only
  /// once it commits. GRDB starts an observation by reading on a reader until it gets the writer's
  /// access, so a stream started inside a transaction holds one of the `readerCount` readers until
  /// the transaction ends. Every other read and write goes through `read(_:)` and `write(_:)`.
  ///
  /// The lock ends the stream without an error, and a stream made while the database is locked has
  /// finished already. A stream made on a database that was never opened fails with
  /// `NyxDatabaseError.closed`.
  func observe<T: Sendable>(
    _ value: @escaping @Sendable (Database) throws -> T
  ) -> AsyncThrowingStream<T, any Error> {
    if registry.isLocked {
      return AsyncThrowingStream { $0.finish() }
    }
    guard state.withLock({ $0.pool }) != nil else {
      return AsyncThrowingStream { $0.finish(throwing: NyxDatabaseError.closed) }
    }
    return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task { [self] in
        // A stream ends quietly at the lock, and when the pool it reads is replaced: the second
        // one goes on in the new pool
        while !Task.isCancelled, !registry.isLocked, let pool = state.withLock({ $0.pool }) {
          do {
            for try await element in StoreObservation.stream(
              in: pool, registry: registry, failure: { [self] in classified($0) }, value)
            {
              continuation.yield(element)
            }
          } catch {
            continuation.finish(throwing: error)
            return
          }
          if state.withLock({ $0.pool }) === pool { break }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Runs `block` in one write transaction, as `GRDBTransactionRunner` documents.
  ///
  /// - Throws: `NyxDatabaseError.closed` when the database is locked, or the lock aborted the
  ///   transaction; otherwise what the block, the begin or the end throws.
  func inTransaction<R>(
    isolation: isolated (any Actor)? = #isolation,
    _ block: () async throws -> R
  ) async throws -> R {
    if let session = currentSession {
      // Nested: the outer transaction's, which a failure here rolls back at its end
      do {
        return try await block()
      } catch {
        session.markChildFailed()
        throw error
      }
    }

    let pool = try currentPool()
    let identity = ObjectIdentifier(self)
    let session: TransactionSession
    do {
      session = try await TransactionSession.begin(
        on: pool, database: identity,
        register: { [self] in try register($0) },
        onFinished: { [self] in sessionFinished(ObjectIdentifier($0)) })
    } catch {
      throw classified(error, writer: true)
    }
    let outcome: Result<R, any Error>
    do {
      outcome = .success(
        try await TransactionSession.$current.withValue(session) { try await block() })
    } catch {
      outcome = .failure(error)
    }
    switch outcome {
    case .success:
      do {
        try await session.end(commit: !session.hasFailedChild)
      } catch {
        throw classified(error, writer: true)
      }
    case .failure:
      // The block's error wins over a failed rollback
      try? await session.end(commit: false)
    }
    return try outcome.get()
  }

  /// The transaction of this database that the calling task runs in.
  private var currentSession: TransactionSession? {
    guard let session = TransactionSession.current,
      session.database == ObjectIdentifier(self)
    else { return nil }
    return session
  }

  // MARK: - Opening

  /// The configuration of every connection: the SQLCipher check and the key first, at most
  /// `readerCount` readers, kept open, and, for the tests, `statementObserver` traced on each
  /// connection once it is keyed.
  static func configuration(
    _ passphrase: DatabasePassphrase,
    statementObserver: (@Sendable (String) -> Void)? = nil
  ) -> Configuration {
    var configuration = Configuration()
    configuration.foreignKeysEnabled = true
    configuration.maximumReaderCount = readerCount
    configuration.persistentReadOnlyConnections = true
    configuration.prepareDatabase { db in
      try requireSQLCipher(version: String.fetchOne(db, sql: "PRAGMA cipher_version"))
      try passphrase.key(db)
      try db.execute(sql: "PRAGMA journal_size_limit = \(journalSizeLimit)")
      // A deleted row is overwritten in its page, not left in a free page until a VACUUM
      try db.execute(sql: "PRAGMA secure_delete = ON")
      db.add(function: .nyxContains)
      if let statementObserver {
        db.trace(options: .statement) { event in
          if case .statement(let statement) = event { statementObserver(statement.sql) }
        }
      }
    }
    return configuration
  }

  /// Returns when `version`, what `PRAGMA cipher_version` gave, names a SQLCipher version.
  ///
  /// - Throws: `NyxDatabaseError.notSQLCipher` for no version or an empty one.
  static func requireSQLCipher(version: String?) throws {
    guard let version, !version.isEmpty else {
      NyxLog(.persistence).security("Refusing a database connection: its SQLite is not SQLCipher")
      throw NyxDatabaseError.notSQLCipher
    }
  }

  /// Opens `count` readers of `pool`: `count` reads at once, each holding its reader until every
  /// one has started, so the pool has opened that many before it is handed out. Returns when the
  /// reads have ended.
  ///
  /// - Throws: what opening a reader throws, such as GRDB's `DatabaseError` `SQLITE_CANTOPEN`.
  static func openReaders(of pool: DatabasePool, count: Int = readerCount) throws {
    let opening = ReaderOpening(count: count)
    let ended = DispatchGroup()
    for _ in 0..<count {
      ended.enter()
      pool.asyncRead { result in
        opening.arrive(result.map { _ in () })
        ended.leave()
      }
    }
    ended.wait()
    try opening.outcome.get()
  }

  /// Creates `directory` when there is none, gives it the database's file protection, which the
  /// files created in it later take, and excludes it from backups.
  static func prepareDirectory(_ directory: URL, fileManager: FileManager = .default) throws {
    try fileManager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: fileProtection])
    try fileManager.setAttributes(
      [.protectionKey: fileProtection], ofItemAtPath: directory.path(percentEncoded: false))
    try directory.excludeFromBackup()
  }

  /// Sets the database's file protection on the file at `url` and on its `-wal` and `-shm`, each
  /// one that exists, in case one was created before its directory had the protection.
  static func protectFiles(of url: URL, fileManager: FileManager = .default) throws {
    for suffix in ["", "-wal", "-shm"] {
      let path = url.path(percentEncoded: false) + suffix
      guard fileManager.fileExists(atPath: path) else { continue }
      try fileManager.setAttributes([.protectionKey: fileProtection], ofItemAtPath: path)
    }
  }
}

/// The reads of `NyxDatabase.openReaders(of:count:)`: each waits in `arrive(_:)`, holding its
/// reader, until all of them have arrived or one could not open its reader.
private final class ReaderOpening: @unchecked Sendable {
  // Guards everything below, and wakes the waiting reads.
  private let condition = NSCondition()
  private let count: Int
  private var arrived = 0
  private var failure: (any Error)?

  init(count: Int) {
    self.count = count
  }

  /// The first failure, if a read had one.
  var outcome: Result<Void, any Error> {
    condition.withLock { failure.map { .failure($0) } ?? .success(()) }
  }

  /// Records a read's start, or its failure, then waits until every read has arrived or one
  /// failed.
  func arrive(_ start: Result<Void, any Error>) {
    condition.lock()
    defer { condition.unlock() }
    if case .failure(let error) = start, failure == nil {
      failure = error
    }
    arrived += 1
    condition.broadcast()
    while arrived < count, failure == nil {
      condition.wait()
    }
  }
}
