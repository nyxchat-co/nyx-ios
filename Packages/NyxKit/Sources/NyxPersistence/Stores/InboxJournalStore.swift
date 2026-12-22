import GRDB
import NyxFoundation

/// What `InboxJournalStore.admit(_:maxAttempts:)` found: the journal `row` of the frame, and
/// whether the call wrote it.
public struct InboxJournalAdmission: Sendable, Hashable {
  /// The row as the call left it: a `PENDING` row is claimed for a run of the handlers (see
  /// `InboxJournalStore.claim(_:maxAttempts:)`), so its attempts include this run; a row given up
  /// on in the call is `DEAD`.
  public var row: InboxJournalRecord
  /// True when the frame was not in the journal and this call inserted its `PENDING` row.
  public var isNew: Bool

  public init(row: InboxJournalRecord, isNew: Bool) {
    self.row = row
    self.isNew = isNew
  }
}

/// What `InboxJournalStore` refuses.
public enum InboxJournalError: Error, Equatable, Sendable {
  /// `admit(_:maxAttempts:)` was given a row that is not `PENDING`: a frame is admitted `PENDING`.
  case candidateNotPending
}

/// The inbound journal (`inbox_journal`, `InboxJournalRecord`): nyx-android's `InboxJournalDao`
/// (`data/local/database/dao/InboxJournalDao.kt`), one method per DAO method, with its SQL.
///
/// `WebSocketManager`'s dispatch stage is the only writer and is a single task, so the methods
/// that touch one row need no more than the guards in their WHERE clauses: a state change applies
/// only to a `PENDING` row, so a late call can neither revive a `DONE` row nor undo a `DEAD` one.
/// The check-then-write of `admit`, `claim` and `recordFailure` runs in one write transaction.
///
/// `attempts` counts the runs of the handlers started, not the runs that failed: a run is counted
/// when it is claimed, before any handler acts. A run that never returns (the process dies, a
/// native call hangs) therefore still spends its attempt, and a row cannot be replayed at every
/// session start without bound. A run that ends only because the session closed under it says
/// nothing about the frame, and gives its attempt back (`releaseAttempt(_:)`).
public struct InboxJournalStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Writes `row`; a frame or a (sender, id) pair already journaled keeps its row (IGNORE).
  ///
  /// - Returns: The new row id, or -1 when the frame or the pair was already stored.
  public func insert(_ row: InboxJournalRecord) async throws -> Int64 {
    try await database.write { db in try Self.insert(row, db) }
  }

  public func get(_ digest: String) async throws -> InboxJournalRecord? {
    try await database.read { db in try Self.get(digest, db) }
  }

  /// Every `PENDING` row, in the order the frames were taken in.
  public func pending() async throws -> [InboxJournalRecord] {
    try await database.read { db in
      try InboxJournalRecord.fetchAll(
        db, sql: "SELECT * FROM inbox_journal WHERE state = 'PENDING' ORDER BY rowid ASC")
    }
  }

  /// `DONE`: the handlers ran to the end. Drops the payload.
  ///
  /// - Returns: 1 when a `PENDING` row changed.
  public func markDone(_ digest: String) async throws -> Int {
    try await database.write { db in try Self.settle(digest, to: .done, db) }
  }

  /// `DEAD`: given up on. Drops the payload.
  ///
  /// - Returns: 1 when a `PENDING` row changed.
  public func markDead(_ digest: String) async throws -> Int {
    try await database.write { db in try Self.settle(digest, to: .dead, db) }
  }

  /// Gives back the attempt of a run that said nothing about the frame.
  ///
  /// - Returns: 1 when a `PENDING` row changed.
  public func releaseAttempt(_ digest: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE inbox_journal SET attempts = attempts - 1 \
          WHERE frame_digest = :digest AND state = 'PENDING' AND attempts > 0
          """,
        arguments: ["digest": digest])
      return db.changesCount
    }
  }

  /// Deletes the `DONE` and `DEAD` rows taken in strictly before `cutoff`. A `PENDING` row is never
  /// deleted: its frame has still to be handled.
  ///
  /// - Returns: How many rows went.
  public func pruneSettledBefore(_ cutoff: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM inbox_journal WHERE state IN ('DONE', 'DEAD') AND received_at < :cutoff",
        arguments: ["cutoff": cutoff])
      return db.changesCount
    }
  }

  public func count() async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM inbox_journal") ?? 0
    }
  }

  /// Takes a frame in for a run of the handlers: returns the row it already has, or writes
  /// `candidate` as its `PENDING` row, in one transaction, and claims the run. A frame already
  /// there is found by its digest, or by its (sender, message id) when the same sender packed the
  /// same message again; a `DONE` or `DEAD` row found keeps its state, and a `PENDING` one is the
  /// frame's retry.
  public func admit(_ candidate: InboxJournalRecord, maxAttempts: Int) async throws
    -> InboxJournalAdmission
  {
    guard candidate.state == InboxJournalState.pending.rawValue else {
      throw InboxJournalError.candidateNotPending
    }
    return try await database.write { db in
      let existing =
        try Self.get(candidate.frameDigest, db)
        ?? InboxJournalRecord.fetchOne(
          db,
          sql: """
            SELECT * FROM inbox_journal WHERE sender_did = :senderDid AND message_id = :messageId
            """,
          arguments: ["senderDid": candidate.senderDid, "messageId": candidate.messageId])
      if let existing {
        let claimed = try Self.claim(existing.frameDigest, maxAttempts: maxAttempts, db)
        return InboxJournalAdmission(row: claimed ?? existing, isNew: false)
      }
      var first = candidate
      first.attempts = 1
      _ = try Self.insert(first, db)
      return InboxJournalAdmission(row: first, isNew: true)
    }
  }

  /// Counts a run of the handlers on the row `digest`, before any handler acts, in one
  /// transaction. A `PENDING` row whose `maxAttempts` runs are all spent is marked `DEAD` instead
  /// and not run again.
  ///
  /// - Returns: The row as it stands afterwards (`DEAD` when its budget was spent, `DONE` or `DEAD`
  ///   as they were), or nil when there is none.
  public func claim(_ digest: String, maxAttempts: Int) async throws -> InboxJournalRecord? {
    try await database.write { db in try Self.claim(digest, maxAttempts: maxAttempts, db) }
  }

  /// Settles a run of the handlers that failed on the `PENDING` row `digest`: the run was counted
  /// when it was claimed, so the row goes `DEAD` once `maxAttempts` runs have been spent.
  ///
  /// - Returns: The row as it stands afterwards, or nil when it is no longer `PENDING`.
  public func recordFailure(_ digest: String, maxAttempts: Int) async throws
    -> InboxJournalRecord?
  {
    try await database.write { db in
      guard let row = try Self.get(digest, db), row.state == InboxJournalState.pending.rawValue
      else { return nil }
      if row.attempts < maxAttempts { return row }
      _ = try Self.settle(digest, to: .dead, db)
      return try Self.get(digest, db)
    }
  }

  // MARK: - Statements run inside a transaction

  private static func insert(_ row: InboxJournalRecord, _ db: Database) throws -> Int64 {
    try row.insert(db, onConflict: .ignore)
    return db.changesCount > 0 ? db.lastInsertedRowID : -1
  }

  private static func get(_ digest: String, _ db: Database) throws -> InboxJournalRecord? {
    try InboxJournalRecord.fetchOne(
      db, sql: "SELECT * FROM inbox_journal WHERE frame_digest = :digest",
      arguments: ["digest": digest])
  }

  private static func settle(_ digest: String, to state: InboxJournalState, _ db: Database) throws
    -> Int
  {
    try db.execute(
      sql: """
        UPDATE inbox_journal SET state = :state, payload = NULL \
        WHERE frame_digest = :digest AND state = 'PENDING'
        """,
      arguments: ["state": state.rawValue, "digest": digest])
    return db.changesCount
  }

  private static func claim(_ digest: String, maxAttempts: Int, _ db: Database) throws
    -> InboxJournalRecord?
  {
    guard let row = try get(digest, db) else { return nil }
    if row.state != InboxJournalState.pending.rawValue { return row }
    if row.attempts >= maxAttempts {
      _ = try settle(digest, to: .dead, db)
    } else {
      try db.execute(
        sql: """
          UPDATE inbox_journal SET attempts = attempts + 1 \
          WHERE frame_digest = :digest AND state = 'PENDING'
          """,
        arguments: ["digest": digest])
    }
    return try get(digest, db)
  }
}
