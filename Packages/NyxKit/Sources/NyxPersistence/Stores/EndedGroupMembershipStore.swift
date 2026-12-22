import GRDB

/// Our ended group memberships (`docs/protocols/groups.md`, "Leaving and removal"): nyx-android's
/// `EndedGroupMembershipDao`, one method per DAO method, with its SQL. The group DIDs we no longer
/// hold a member row for, why each membership ended, and whether the DID's keys have been deleted
/// from Navia.
///
/// Each write is a transaction of its own, or part of the `GRDBTransactionRunner` transaction the
/// caller runs in. The stream is Room's `Flow`: a `ValueObservation` that gives the query's result
/// now and again after each commit that changes what it read, and fails with the query's error.
public struct EndedGroupMembershipStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Records that the membership of `row`'s group DID ended.
  ///
  /// IGNORE: a DID ends one membership, and the first record of it stays.
  ///
  /// - Returns: The new row id, or -1 when the DID was already recorded.
  @discardableResult
  public func record(_ row: EndedGroupMembershipRecord) async throws -> Int64 {
    try await database.write { db in
      return try row.insertOrIgnore(db)
    }
  }

  /// The memberships that ended before `endedBefore` whose DID still has its keys in Navia, oldest
  /// first.
  public func getWithKeysEndedBefore(endedBefore: Int64) async throws
    -> [EndedGroupMembershipRecord]
  {
    try await database.read { db in
      try EndedGroupMembershipRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM ended_group_memberships WHERE keys_deleted_at IS NULL AND ended_at < \
          :endedBefore ORDER BY ended_at ASC
          """,
        arguments: ["endedBefore": endedBefore])
    }
  }

  /// Records that the keys of `ourGroupDid` are deleted. Touches a row whose keys are still
  /// recorded as present only, so the first time stays.
  ///
  /// - Returns: The number of rows changed (0 or 1).
  @discardableResult
  public func markKeysDeleted(ourGroupDid: String, deletedAt: Int64) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE ended_group_memberships SET keys_deleted_at = :deletedAt "
          + "WHERE our_group_did = :ourGroupDid AND keys_deleted_at IS NULL",
        arguments: ["deletedAt": deletedAt, "ourGroupDid": ourGroupDid])
      return db.changesCount
    }
  }

  /// Whether the keys of `ourGroupDid` have been deleted, so nothing can be packed from it.
  public func areKeysDeleted(ourGroupDid: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) > 0 FROM ended_group_memberships WHERE our_group_did = :ourGroupDid AND \
          keys_deleted_at IS NOT NULL
          """,
        arguments: ["ourGroupDid": ourGroupDid]) ?? false
    }
  }

  /// Deletes the rows whose keys are gone and whose group conversation was deleted: nothing reads
  /// them any more, and a deleted group keeps none of its DIDs at rest.
  ///
  /// - Returns: The number of rows deleted.
  @discardableResult
  public func deleteSettledOfDeletedGroups() async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM ended_group_memberships WHERE keys_deleted_at IS NOT NULL "
          + "AND group_id NOT IN (SELECT id FROM conversations)")
      return db.changesCount
    }
  }

  /// The groups whose most recent ended membership is one the group's creator ended by removing
  /// us, now and on every change. A group we joined again keeps its row; whether the group is
  /// still closed is the conversation's to say.
  public func getGroupsWeWereRemovedFrom() -> AsyncThrowingStream<[String], any Error> {
    database.observe { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT ended.group_id FROM ended_group_memberships AS ended WHERE ended.reason = \
          'REMOVED' AND NOT EXISTS (SELECT 1 FROM ended_group_memberships AS later WHERE \
          later.group_id = ended.group_id AND later.ended_at > ended.ended_at)
          """)
    }
  }

  /// Whether `groupId` is one of `getGroupsWeWereRemovedFrom()`: its most recent ended membership
  /// is one the group's creator ended by removing us.
  public func wereWeRemovedFrom(groupId: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) > 0 FROM ended_group_memberships AS ended WHERE ended.group_id = \
          :groupId AND ended.reason = 'REMOVED' AND NOT EXISTS (SELECT 1 FROM \
          ended_group_memberships AS later WHERE later.group_id = ended.group_id AND \
          later.ended_at > ended.ended_at)
          """,
        arguments: ["groupId": groupId]) ?? false
    }
  }
}
