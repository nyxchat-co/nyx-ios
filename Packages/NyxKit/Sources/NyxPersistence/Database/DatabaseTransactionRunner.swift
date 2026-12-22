import Foundation
import GRDB

/// Runs a block of database work as one atomic unit.
///
/// It is a protocol rather than a direct transaction call so repositories stay testable against
/// fakes of their stores, as on Android, where `withTransaction` needs a real Room instance.
///
/// ```swift
/// let stored = try await transaction {
///   try await inviteStore.insert(invite)
///   return true
/// }
/// ```
public protocol DatabaseTransactionRunner: Sendable {
  /// Runs `block` in one transaction, in the caller's isolation: everything it writes commits
  /// together when it returns, or nothing does when it throws, and the error is rethrown.
  func run<R>(
    isolation: isolated (any Actor)?,
    _ block: () async throws -> R
  ) async throws -> R
}

extension DatabaseTransactionRunner {
  /// `run(isolation:_:)` in the caller's isolation, as Android's `operator fun invoke`.
  public func callAsFunction<R>(
    isolation: isolated (any Actor)? = #isolation,
    _ block: () async throws -> R
  ) async throws -> R {
    try await run(isolation: isolation, block)
  }
}

/// The transaction runner of the app's database: nyx-android's `RoomTransactionRunner`, which
/// runs the block in `withTransaction`.
///
/// It keeps the semantics of Room's transactions on SQLCipher's `SQLiteSession`:
/// - The transaction is `BEGIN IMMEDIATE`, as Room begins one in WAL mode, and holds the writer
///   connection until the block ends: other writes wait for it, reads on other connections go on
///   and see none of it before it commits.
/// - A read or write of `NyxDatabase` from the block, or from a child task of it, runs inside the
///   transaction and sees what it wrote so far. A write there is a nested transaction, as a Room
///   DAO write is.
/// - A runner called from inside the block joins the transaction instead of starting one.
/// - When the block throws, everything rolls back and the error is rethrown. When a nested
///   transaction (a nested runner's block, or a write) throws, the whole transaction rolls back
///   at its end even if the block caught the error and returned: Android's `SQLiteSession` marks
///   the outer transaction failed when a child ends without success. The runner then returns the
///   block's result, with nothing committed.
///
/// The block must not wait for a database write it does not run itself (from a detached task,
/// which does not join the transaction): that write waits for the transaction to end, as it would
/// on Android.
public struct GRDBTransactionRunner: DatabaseTransactionRunner {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  public func run<R>(
    isolation: isolated (any Actor)?,
    _ block: () async throws -> R
  ) async throws -> R {
    try await database.inTransaction(isolation: isolation, block)
  }
}

/// One write transaction held open on the writer connection while the async block of a
/// `GRDBTransactionRunner` runs.
///
/// GRDB runs database work in synchronous closures on each connection's queue, and a transaction
/// cannot stay open across them. The session takes the writer for the whole transaction: a closure
/// on the writer's queue begins the transaction, then runs the work the block sends it
/// (`perform(_:)`), one piece at a time, until the block ends and `end(commit:)` sends the
/// `COMMIT` or `ROLLBACK`. The queue's thread waits between pieces, which holds the writer as
/// Room's transaction thread holds its connection.
///
/// The lock of the database ends a session that is still running with `abortForLock()`, which
/// rolls the transaction back and frees the writer, so closing the pool never waits for a block
/// that does not end.
final class TransactionSession: @unchecked Sendable {
  /// The transaction the calling task runs in.
  @TaskLocal static var current: TransactionSession?

  /// The `NyxDatabase` the transaction belongs to.
  let database: ObjectIdentifier

  /// One piece of work for the writer, and what ends it when it is never run.
  private struct Work {
    let run: @Sendable (Database) -> Void
    let fail: @Sendable (any Error) -> Void
  }

  // Guards everything below, and signals the writer's thread when work arrives.
  private let condition = NSCondition()
  private var work: [Work] = []
  private var ending: (@Sendable (Database) -> Void)?
  private var childFailed = false
  private var aborted = false
  private let onFinished: @Sendable (TransactionSession) -> Void

  private init(
    database: ObjectIdentifier, onFinished: @escaping @Sendable (TransactionSession) -> Void
  ) {
    self.database = database
    self.onFinished = onFinished
  }

  /// Begins an immediate transaction on `pool`'s writer and returns once it has begun; from then
  /// on the writer serves the session until it ends.
  ///
  /// `register` gets the session before the writer is asked for, so the database knows of it from
  /// the start, and `onFinished` runs once the writer is free of it again, or at once when it
  /// could not begin.
  ///
  /// - Throws: what `register` throws, before anything begins; otherwise what `BEGIN IMMEDIATE
  ///   TRANSACTION` throws.
  static func begin(
    on pool: DatabasePool,
    database: ObjectIdentifier,
    register: (TransactionSession) throws -> Void = { _ in },
    onFinished: @escaping @Sendable (TransactionSession) -> Void = { _ in }
  ) async throws -> TransactionSession {
    let session = TransactionSession(database: database, onFinished: onFinished)
    try register(session)
    do {
      try await withCheckedThrowingContinuation { (began: CheckedContinuation<Void, any Error>) in
        pool.asyncWriteWithoutTransaction { db in
          do {
            try db.beginTransaction(.immediate)
          } catch {
            began.resume(throwing: error)
            return
          }
          began.resume()
          session.serve(db)
        }
      }
    } catch {
      onFinished(session)
      throw error
    }
    return session
  }

  /// True once a nested transaction ended in failure.
  var hasFailedChild: Bool {
    condition.withLock { childFailed }
  }

  /// Marks a nested transaction failed, so the transaction rolls back at its end.
  func markChildFailed() {
    condition.withLock { childFailed = true }
  }

  /// Runs `body` on the writer, inside the transaction.
  ///
  /// - Throws: `NyxDatabaseError.closed` once the lock aborted the transaction,
  ///   `NyxDatabaseError.transactionEnded` once it has ended; otherwise what `body` throws.
  func perform<T: Sendable>(_ body: @escaping @Sendable (Database) throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, any Error>) in
      let refusal: NyxDatabaseError? = condition.withLock {
        if aborted { return .closed }
        guard ending == nil else { return .transactionEnded }
        work.append(
          Work(
            run: { db in done.resume(with: Result { try body(db) }) },
            fail: { error in done.resume(throwing: error) }))
        condition.signal()
        return nil
      }
      if let refusal {
        done.resume(throwing: refusal)
      }
    }
  }

  /// Ends the transaction: `COMMIT` when `commit` is true, else `ROLLBACK`, after the work already
  /// sent. Work sent afterwards is refused.
  ///
  /// - Throws: `NyxDatabaseError.closed` when the lock aborted the transaction, which it rolled
  ///   back; otherwise what the `COMMIT` or `ROLLBACK` throws; a failed `COMMIT` is rolled back.
  func end(commit: Bool) async throws {
    let result = await withCheckedContinuation {
      (done: CheckedContinuation<Result<Void, any Error>, Never>) in
      let refused = condition.withLock {
        if aborted { return true }
        ending = { db in done.resume(returning: Result { try Self.finish(db, commit: commit) }) }
        condition.signal()
        return false
      }
      if refused { done.resume(returning: .failure(NyxDatabaseError.closed)) }
    }
    try result.get()
  }

  /// Ends the transaction for the lock of the database: the work not yet run fails with
  /// `NyxDatabaseError.closed`, the transaction rolls back as soon as the piece running ends, and
  /// the writer is free again. Every later `perform(_:)` and `end(commit:)` throws the same. A
  /// transaction whose `end(commit:)` is already sent finishes as sent.
  func abortForLock() {
    let dropped: [Work] = condition.withLock {
      guard !aborted else { return [] }
      aborted = true
      defer { work = [] }
      if ending == nil {
        ending = { db in try? db.rollback() }
      }
      condition.signal()
      return work
    }
    for piece in dropped { piece.fail(NyxDatabaseError.closed) }
  }

  /// The writer's side: runs the work sent, in order, until the ending, which it runs last.
  private func serve(_ db: Database) {
    defer { onFinished(self) }
    while true {
      condition.lock()
      while work.isEmpty && ending == nil {
        condition.wait()
      }
      if !work.isEmpty {
        let next = work.removeFirst()
        condition.unlock()
        next.run(db)
        continue
      }
      let last = ending
      condition.unlock()
      last?(db)
      return
    }
  }

  private static func finish(_ db: Database, commit: Bool) throws {
    guard commit else {
      try db.rollback()
      return
    }
    do {
      try db.commit()
    } catch {
      try? db.rollback()
      throw error
    }
  }
}
