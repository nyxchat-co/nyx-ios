import GRDB

/// The group member operations of the app's database: nyx-android's `GroupMemberDao`, one method
/// per DAO method, with its SQL.
///
/// Manages group membership: each member has a unique group DID per group. Used for routing
/// messages to all group members.
///
/// A member who left, or was removed, keeps their row with `left_at` set, as a tombstone
/// (`docs/protocols/groups.md`, "Leaving and removal"). Routing, sending and the member list read
/// only rows with `left_at IS NULL`. The DID-occupancy checks (`findMemberByGroupDid(_:)`,
/// `isGroupDidUsedOutside(groupDid:groupId:)`, `getGroupDidsOutside(groupId:)`) and
/// `getMember(groupId:groupDid:)` still see tombstones, so a DID that left is never valid anywhere
/// on the device again and a roster never brings it back.
///
/// Each write is a transaction of its own, or part of the `GRDBTransactionRunner` transaction the
/// caller runs in. The streams are Room's `Flow`s: a `ValueObservation` that gives the query's
/// result now and again after each commit that changes what it read, and fails with the query's
/// error.
public struct GroupMemberStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Inserts a new group member, keeping any row that already holds the same groupId + groupDid.
  ///
  /// An existing row is never deleted or rewritten: its name, `is_self` flag and `added_at` stay
  /// exactly as they are. A REPLACE here would let a roster or an accept that names a DID we
  /// already hold turn our own membership row into somebody else's, or rewrite a member's join
  /// time. Renames go through `updateMemberName(groupId:groupDid:displayName:)`.
  ///
  /// - Returns: The new row id, or -1 when the (groupId, groupDid) row already exists.
  @discardableResult
  public func insertMember(_ member: GroupMemberRecord) async throws -> Int64 {
    try await database.write { db in
      return try member.insertOrIgnore(db)
    }
  }

  /// Deletes a member from a group: the row with `member`'s (groupId, groupDid).
  public func deleteMember(_ member: GroupMemberRecord) async throws {
    _ = try await database.write { db in try member.delete(db) }
  }

  /// The current members of a group, members who left excluded, in join order, now and on every
  /// change.
  public func getMembersForGroup(groupId: String) -> AsyncThrowingStream<
    [GroupMemberRecord], any Error
  > {
    database.observe { db in
      try GroupMemberRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM group_members WHERE group_id = :groupId AND left_at IS NULL ORDER BY \
          added_at ASC
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// Every row of a group, members who left included, in join order, now and on every change.
  ///
  /// For naming the senders of the group's messages: a member who left keeps the name their old
  /// messages are signed with.
  public func getMembersIncludingLeft(groupId: String) -> AsyncThrowingStream<
    [GroupMemberRecord], any Error
  > {
    database.observe { db in
      try GroupMemberRecord.fetchAll(
        db, sql: "SELECT * FROM group_members WHERE group_id = :groupId ORDER BY added_at ASC",
        arguments: ["groupId": groupId])
    }
  }

  /// The rows of members who left, across every group, now and on every change.
  ///
  /// For naming the senders of old messages outside the chat screen, in the chat-list preview and
  /// in message search: a member who left is no longer one of the conversation's participants.
  public func getLeftMembers() -> AsyncThrowingStream<[GroupMemberRecord], any Error> {
    database.observe { db in
      try GroupMemberRecord.fetchAll(
        db, sql: "SELECT * FROM group_members WHERE left_at IS NOT NULL")
    }
  }

  /// Every row of a group (snapshot), members who left included: the rows a contact's group DID
  /// is looked up in to tell a current member from one whose membership ended.
  public func getAllRowsForGroup(groupId: String) async throws -> [GroupMemberRecord] {
    try await database.read { db in
      try GroupMemberRecord.fetchAll(
        db, sql: "SELECT * FROM group_members WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
    }
  }

  /// The current members of a group (snapshot), members who left excluded, in join order.
  ///
  /// The roster we send and the conversation's participants are built from this.
  public func getMembersForGroupSnapshot(groupId: String) async throws -> [GroupMemberRecord] {
    try await database.read { db in
      try GroupMemberRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM group_members WHERE group_id = :groupId AND left_at IS NULL ORDER BY \
          added_at ASC
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// The member with `groupDid` within a group, a member who left included.
  ///
  /// A row with `leftAt` set is a tombstone: a caller that needs a current member checks it.
  public func getMember(groupId: String, groupDid: String) async throws -> GroupMemberRecord? {
    try await database.read { db in
      try GroupMemberRecord.fetchOne(
        db, sql: "SELECT * FROM group_members WHERE group_id = :groupId AND group_did = :groupDid",
        arguments: ["groupId": groupId, "groupDid": groupDid])
    }
  }

  /// Another member's row with `groupDid`, across every group we are in.
  ///
  /// Excludes our own self rows (`is_self = 1`): it answers "does some other member use this DID".
  /// The schema does not make `group_did` unique, so more than one row can match and this returns
  /// an arbitrary one of them. Uniqueness is enforced by the repository when it writes a member,
  /// not here. Inbound routing therefore reads `findAllRowsByGroupDid(_:)` and fails closed on
  /// ambiguity; this is only a "is the DID spoken for" check.
  ///
  /// A member who left still counts: their DID stays spoken for.
  ///
  /// Its one caller on Android, `WhistleRepositoryImpl.isDidAlreadyInUse`, still refuses our own
  /// group DIDs, because it also searches every conversation's participants, and each of our self
  /// rows is listed there: `createGroup` writes the self row together with a group conversation
  /// that names it, `acceptIncomingInvite` writes both in one transaction and mirrors the member
  /// table onto the conversation, and deleting a group conversation deletes its member rows in the
  /// same transaction. The member table is what that check needs for other members' DIDs.
  public func findMemberByGroupDid(_ groupDid: String) async throws -> GroupMemberRecord? {
    try await database.read { db in
      try GroupMemberRecord.fetchOne(
        db,
        sql: "SELECT * FROM group_members WHERE group_did = :groupDid AND is_self = 0 LIMIT 1",
        arguments: ["groupDid": groupDid])
    }
  }

  /// Every current row carrying `groupDid`, in every group, our own self rows included, members
  /// who left excluded.
  ///
  /// Inbound routing maps a sender's group DID back to its group with this, and needs every row to
  /// see whether that mapping is ambiguous. A member who left resolves to no group, so their frames
  /// are dropped like a stranger's.
  public func findAllRowsByGroupDid(_ groupDid: String) async throws -> [GroupMemberRecord] {
    try await database.read { db in
      try GroupMemberRecord.fetchAll(
        db, sql: "SELECT * FROM group_members WHERE group_did = :groupDid AND left_at IS NULL",
        arguments: ["groupDid": groupDid])
    }
  }

  /// Whether any group has a row for `groupDid`, our own self rows and members who left included.
  public func hasRow(groupDid: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM group_members WHERE group_did = :groupDid)",
        arguments: ["groupDid": groupDid]) ?? false
    }
  }

  /// Whether any group other than `groupId` already has a row for `groupDid`, our own self rows
  /// and members who left included.
  ///
  /// A group DID belongs to exactly one group. A roster entry, an accept or an invite naming a DID
  /// that another group already holds would make inbound routing by `from` ambiguous.
  public func isGroupDidUsedOutside(groupDid: String, groupId: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: Self.groupDidUsedOutsideSQL,
        arguments: ["groupDid": groupDid, "groupId": groupId]) ?? false
    }
  }

  /// The query of `isGroupDidUsedOutside(groupDid:groupId:)`, which the tests count.
  static let groupDidUsedOutsideSQL =
    "SELECT COUNT(*) > 0 FROM group_members WHERE group_did = :groupDid AND group_id != :groupId"

  /// Every group DID that a group other than `groupId` has a row for, our own self rows and
  /// members who left included.
  ///
  /// The set form of `isGroupDidUsedOutside(groupDid:groupId:)`, for a roster that checks all of
  /// its new entries in one read instead of one query per entry.
  public func getGroupDidsOutside(groupId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db, sql: Self.groupDidsOutsideSQL, arguments: ["groupId": groupId])
    }
  }

  /// The query of `getGroupDidsOutside(groupId:)`, which the tests count.
  static let groupDidsOutsideSQL =
    "SELECT DISTINCT group_did FROM group_members WHERE group_id != :groupId"

  /// Our own membership record for a group.
  public func getSelfMember(groupId: String) async throws -> GroupMemberRecord? {
    try await database.read { db in
      try GroupMemberRecord.fetchOne(
        db, sql: "SELECT * FROM group_members WHERE group_id = :groupId AND is_self = 1",
        arguments: ["groupId": groupId])
    }
  }

  /// Our group DID for a specific group.
  public func getOurGroupDid(groupId: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db, sql: "SELECT group_did FROM group_members WHERE group_id = :groupId AND is_self = 1",
        arguments: ["groupId": groupId])
    }
  }

  /// The group whose own member row carries `groupDid`: the group a frame addressed to that DID
  /// belongs to. Nil when none of our current rows has it.
  public func findGroupIdByOurDid(_ groupDid: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db,
        sql: """
          SELECT group_id FROM group_members WHERE group_did = :groupDid AND is_self = 1 \
          AND left_at IS NULL LIMIT 1
          """,
        arguments: ["groupDid": groupDid])
    }
  }

  /// The group DID of `groupId`'s creator, as our own row records it (`docs/protocols/groups.md`,
  /// "Leaving and removal"); nil when we are not in the group or do not know who created it.
  public func getAdminDid(groupId: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db, sql: "SELECT admin_did FROM group_members WHERE group_id = :groupId AND is_self = 1",
        arguments: ["groupId": groupId])
    }
  }

  /// Records `adminDid` as `groupId`'s creator on our own row, when the row records none yet. A
  /// creator once recorded is never replaced.
  ///
  /// - Returns: The number of rows changed (0 or 1).
  @discardableResult
  public func fillAdminDid(groupId: String, adminDid: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_members SET admin_did = :adminDid WHERE group_id = :groupId AND is_self = 1 \
          AND admin_did IS NULL
          """,
        arguments: ["adminDid": adminDid, "groupId": groupId])
      return db.changesCount
    }
  }

  /// The groups we are in whose recorded admin is somebody else.
  public func getGroupsWithAnotherAdmin() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_id FROM group_members WHERE is_self = 1 AND admin_did IS NOT NULL AND \
          admin_did != group_did
          """)
    }
  }

  /// Hands the admin our own row of `groupId` records from `from` on to `to`.
  public func repointAdmin(groupId: String, from: String, to: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_members SET admin_did = :to WHERE group_id = :groupId AND is_self = 1 AND \
          admin_did = :from
          """,
        arguments: ["groupId": groupId, "from": from, "to": to])
    }
  }

  /// Whether our row of the group DID `ourDid` records `did` as the group's admin.
  public func recordsAsAdmin(ourDid: String, did: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS(SELECT 1 FROM group_members WHERE group_did = :ourDid AND is_self = 1 AND \
          admin_did = :did)
          """,
        arguments: ["ourDid": ourDid, "did": did]) ?? false
    }
  }

  /// Records on the row of the current member `did` that they know us as the admin of the group we
  /// speak in as `ourDid`: they run a build that can take it over. Nothing is written where we are
  /// not the admin, or where the row says so already.
  ///
  /// - Returns: The number of rows marked.
  public func markKnowsUsAdmin(ourDid: String, did: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_members SET admin_did = :ourDid WHERE group_did = :did AND is_self = 0 AND \
          left_at IS NULL AND admin_did IS NOT :ourDid AND group_id = (SELECT group_id FROM \
          group_members WHERE group_did = :ourDid AND is_self = 1 AND admin_did = group_did)
          """,
        arguments: ["ourDid": ourDid, "did": did])
      return db.changesCount
    }
  }

  /// Whether `member` of `groupId` can take the group over from us, who speak in it as
  /// `ourGroupDid`: a current member whose row names us, or a DID of ours before this one.
  public func canTakeOver(
    groupId: String, ourGroupDid: String, member: GroupMemberRecord
  ) async throws -> Bool {
    guard !member.isSelf, member.leftAt == nil, let named = member.adminDid else { return false }
    let current = try await currentDidOf(groupId: groupId, did: named)
    return current.utf8.elementsEqual(ourGroupDid.utf8)
  }

  /// Whether `groupId` was handed to us, who speak in it as `ourGroupDid`: we are its admin and
  /// did not create it. Only a creator's own row names nobody who added them; what another member's
  /// leave says does not come into it.
  public func wasHandedTo(groupId: String, ourGroupDid: String) async throws -> Bool {
    guard let us = try await getSelfMember(groupId: groupId), let admin = us.adminDid else {
      return false
    }
    return admin.utf8.elementsEqual(ourGroupDid.utf8) && us.addedByDid != nil
  }

  /// Those of `dids` who are sent a removal of ours again, as the admin of `groupId`: everybody
  /// while we are the one who created it. Once it was handed to us, only those who have said that
  /// they know us as its admin: an app that takes no handover drops such a frame and shows its
  /// owner an empty message, and nothing here is the person's own act.
  public func takeOurRemovals(
    groupId: String, ourGroupDid: String, dids: [String]
  ) async throws -> [String] {
    guard try await wasHandedTo(groupId: groupId, ourGroupDid: ourGroupDid) else { return dids }
    var taking: [String] = []
    for did in dids {
      if let member = try await getMember(groupId: groupId, groupDid: did),
        try await canTakeOver(groupId: groupId, ourGroupDid: ourGroupDid, member: member)
      {
        taking.append(did)
      }
    }
    return taking
  }

  /// Records on the tombstone of a member who left who they named as the next admin; the first name
  /// stays, and none is taken on a tombstone older than `leftSince`. A leaver who named nobody is
  /// recorded as naming themselves, which hands the group to nobody. Only a leaver's own leave names
  /// anybody, and whether it counts is decided from our own row.
  public func nameSuccessor(groupId: String, groupDid: String, named: String, leftSince: Int64)
    async throws
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_members SET admin_did = :named WHERE group_id = :groupId AND group_did = \
          :groupDid AND is_self = 0 AND left_reason = 'LEFT' AND admin_did IS NULL AND left_at >= \
          :leftSince
          """,
        arguments: [
          "groupId": groupId, "groupDid": groupDid, "named": named, "leftSince": leftSince,
        ])
    }
  }

  /// The members of every group who left before `before`.
  public func getLeftBefore(_ before: Int64) async throws -> [GroupMemberRecord] {
    try await database.read { db in
      try GroupMemberRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM group_members WHERE is_self = 0 AND left_reason = 'LEFT' AND left_at < \
          :before
          """,
        arguments: ["before": before])
    }
  }

  /// The group DIDs of all other current members (not self, not left), for message routing.
  public func getOtherMemberDids(groupId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_did FROM group_members WHERE group_id = :groupId AND is_self = 0 AND \
          left_at IS NULL
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// The group DIDs of the other current members of `groupId` who joined after `writtenAt`, each
  /// through no invite of ours that was out by then: a message written at that time is not theirs.
  public func getOtherMemberDidsJoinedAfter(groupId: String, writtenAt: Int64) async throws
    -> [String]
  {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT m.group_did FROM group_members m WHERE m.group_id = :groupId AND m.is_self = 0           AND m.left_at IS NULL AND m.added_at > :writtenAt AND NOT EXISTS (SELECT 1 FROM           group_invites i WHERE i.group_id = m.group_id AND i.accepter_group_did = m.group_did           AND i.created_at <= :writtenAt)
          """,
        arguments: ["groupId": groupId, "writtenAt": writtenAt])
    }
  }

  /// The group DIDs of the current members of `groupId` who joined through the invite of
  /// `addedByDid` (`added_by_did`), members who left excluded.
  ///
  /// With one of our own group DIDs: the members who accepted our invites there, whom nobody but
  /// us may have told the rest of the group about yet.
  public func getOtherMemberDidsAddedBy(groupId: String, addedByDid: String) async throws
    -> [String]
  {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_did FROM group_members WHERE group_id = :groupId AND is_self = 0 AND \
          left_at IS NULL AND added_by_did = :addedByDid
          """,
        arguments: ["groupId": groupId, "addedByDid": addedByDid])
    }
  }

  /// The group DIDs of the members of `groupId` whose row is the tombstone of a removal
  /// (`left_reason` `REMOVED`, `docs/protocols/groups.md`, "Leaving and removal").
  public func getRemovedMemberDids(groupId: String) async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_did FROM group_members WHERE group_id = :groupId AND is_self = 0 AND \
          left_at IS NOT NULL AND left_reason = 'REMOVED'
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// The number of current members of a group, members who left excluded.
  public func getMemberCount(groupId: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM group_members WHERE group_id = :groupId AND left_at IS NULL",
        arguments: ["groupId": groupId]) ?? 0
    }
  }

  /// Whether a DID is a current member of a group; a member who left is not.
  public func isMember(groupId: String, groupDid: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) > 0 FROM group_members WHERE group_id = :groupId AND group_did = \
          :groupDid AND left_at IS NULL
          """,
        arguments: ["groupId": groupId, "groupDid": groupDid]) ?? false
    }
  }

  /// Turns another member's row into a tombstone: sets when they left and why.
  ///
  /// Touches only a current member's row other than ours, so a second leave for the same member
  /// keeps the first `left_at`.
  ///
  /// - Returns: The number of rows changed (0 or 1).
  @discardableResult
  public func markLeft(groupId: String, groupDid: String, leftAt: Int64, reason: String)
    async throws -> Int
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_members SET left_at = :leftAt, left_reason = :reason, admin_did = NULL WHERE group_id = \
          :groupId AND group_did = :groupDid AND is_self = 0 AND left_at IS NULL
          """,
        arguments: ["leftAt": leftAt, "reason": reason, "groupId": groupId, "groupDid": groupDid])
      return db.changesCount
    }
  }

  /// Deletes all members of a group, tombstones included. Used when deleting a group.
  public func deleteAllMembersForGroup(groupId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_members WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
    }
  }

  /// Deletes the current members of a group, our own row included, and keeps the tombstones of
  /// members who left.
  ///
  /// Used when we leave a group: a tombstone is what still names a member who left before us (they
  /// are no longer one of the conversation's participants) and what keeps their DID spoken for on
  /// this device.
  public func deleteCurrentMembersForGroup(groupId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_members WHERE group_id = :groupId AND left_at IS NULL",
        arguments: ["groupId": groupId])
    }
  }

  /// Deletes a specific member by group DID.
  public func deleteMemberByDid(groupId: String, groupDid: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_members WHERE group_id = :groupId AND group_did = :groupDid",
        arguments: ["groupId": groupId, "groupDid": groupDid])
    }
  }

  /// Every group where we are a member.
  public func getOurGroups() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(db, sql: "SELECT DISTINCT group_id FROM group_members WHERE is_self = 1")
    }
  }

  /// Our own group DID in every group we are in: the DIDs the mediator routes group traffic to
  /// this device on.
  public func getAllOurGroupDids() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(db, sql: "SELECT group_did FROM group_members WHERE is_self = 1")
    }
  }

  /// Sets a member's name and the revision it was set at.
  public func setMemberName(groupId: String, groupDid: String, displayName: String, rev: Int64)
    async throws
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_members SET display_name = :displayName, name_rev = :rev \
          WHERE group_id = :groupId AND group_did = :groupDid
          """,
        arguments: [
          "displayName": displayName, "rev": rev, "groupId": groupId, "groupDid": groupDid,
        ])
    }
  }

  /// Sets our name on our own row in every group, so a roster we send carries it.
  public func setOurName(_ displayName: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE group_members SET display_name = :displayName WHERE is_self = 1",
        arguments: ["displayName": displayName])
    }
  }

  /// Updates a member's display name (when receiving updated member info).
  public func updateMemberName(groupId: String, groupDid: String, displayName: String)
    async throws
  {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_members SET display_name = :displayName WHERE group_id = :groupId AND \
          group_did = :groupDid
          """,
        arguments: ["displayName": displayName, "groupId": groupId, "groupDid": groupDid])
    }
  }

  /// Moves the member `from` of `groupId` to the group DID `to` and keeps `from` in the group as a
  /// tombstone moved at `at`, with `to` as its successor (`group_member_moves`): the group's
  /// retired DIDs. A roster is add-only and a stale one still lists the old DID, and a tombstone is
  /// what it skips; the occupancy checks go on counting the DID, so nobody can be given it again;
  /// a removal that names it finds the member through the successor (`currentDidOf`).
  ///
  /// When `to` already has a row in the group (a roster from a member who applied the move named
  /// it first), it is the same member: the old row only becomes the tombstone.
  ///
  /// What named the member by the old DID follows, in one transaction: who added whom, our record
  /// of the group's creator, the invites that name them, and what is queued for the member (the
  /// roster, leave and removal outboxes) or owed by them (the copies of our messages).
  public func moveDid(groupId: String, from: String, to: String, at: Int64) async throws {
    try await database.write { db in
      guard
        let row = try GroupMemberRecord.fetchOne(
          db, sql: "SELECT * FROM group_members WHERE group_id = :groupId AND group_did = :from",
          arguments: ["groupId": groupId, "from": from])
      else { return }
      let arguments: StatementArguments = ["groupId": groupId, "from": from, "to": to]
      let named =
        try Bool.fetchOne(
          db,
          sql:
            "SELECT EXISTS(SELECT 1 FROM group_members WHERE group_id = :groupId AND group_did = :to)",
          arguments: ["groupId": groupId, "to": to]) ?? false
      if named {
        try db.execute(
          sql: """
            UPDATE group_members SET left_at = :at, left_reason = 'MOVED' \
            WHERE group_id = :groupId AND group_did = :from AND is_self = 0 AND left_at IS NULL
            """,
          arguments: ["groupId": groupId, "from": from, "at": at])
      } else {
        try db.execute(
          sql:
            "UPDATE group_members SET group_did = :to WHERE group_id = :groupId AND group_did = :from",
          arguments: arguments)
        var retired = row
        retired.groupDid = from
        retired.isSelf = false
        retired.adminDid = nil
        retired.leftAt = at
        retired.leftReason = "MOVED"  // `GroupMemberLeftReason.moved`
        _ = try retired.insertOrIgnore(db)
      }
      for sql in [
        "UPDATE group_members SET added_by_did = :to WHERE group_id = :groupId AND added_by_did = :from",
        "UPDATE group_members SET admin_did = :to WHERE group_id = :groupId AND is_self = 1 AND admin_did = :from",
        "UPDATE group_invites SET accepter_group_did = :to WHERE group_id = :groupId AND accepter_group_did = :from",
        "UPDATE incoming_group_invites SET inviter_group_did = :to WHERE group_id = :groupId AND inviter_group_did = :from",
        "UPDATE OR IGNORE group_roster_outbox SET recipient_did = :to WHERE group_id = :groupId AND recipient_did = :from",
        "UPDATE OR IGNORE group_leave_outbox SET recipient_did = :to WHERE group_id = :groupId AND recipient_did = :from",
        "UPDATE OR IGNORE group_remove_outbox SET recipient_did = :to WHERE group_id = :groupId AND recipient_did = :from",
        """
        UPDATE OR IGNORE message_recipients SET recipient_did = :to WHERE recipient_did = :from \
        AND message_id IN (SELECT id FROM messages WHERE conversation_id = :groupId)
        """,
        "INSERT OR REPLACE INTO group_member_moves (group_id, from_did, to_did) VALUES (:groupId, :from, :to)",
      ] {
        try db.execute(sql: sql, arguments: arguments)
      }
    }
  }

  /// For each DID of `groupId` that a member moved to, the DID the member first had: the end of
  /// the move chain, read back. One query for the whole list; a DID that never moved is not in it.
  public func firstDids(groupId: String) async throws -> [String: String] {
    try await database.read { db in
      let moves = try Row.fetchAll(
        db, sql: "SELECT from_did, to_did FROM group_member_moves WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
      let previous = Dictionary(
        moves.map { ($0["to_did"] as String, $0["from_did"] as String) },
        uniquingKeysWith: { first, _ in first })
      var first: [String: String] = [:]
      for did in previous.keys {
        var current = did
        // A chain is never longer than the moves there are; the bound only ends a loop in bad data
        for _ in 0..<previous.count {
          guard let before = previous[current] else { break }
          current = before
        }
        first[did] = current
      }
      return first
    }
  }

  /// The DID `did` stands for now: the one a member who moved went to, followed through every
  /// move; `did` itself for anybody else.
  public func currentDidOf(groupId: String, did: String) async throws -> String {
    try await database.read { db in
      var current = did
      for _ in 0..<8 {
        guard
          let next = try String.fetchOne(
            db,
            sql:
              "SELECT to_did FROM group_member_moves WHERE group_id = :groupId AND from_did = :from",
            arguments: ["groupId": groupId, "from": current])
        else { return current }
        current = next
      }
      return current
    }
  }

  /// Hands the removals queued from our group DID `from` over to `to`: our own DID moved.
  public func reownRemoveOutbox(groupId: String, from: String, to: String) async throws {
    try await database.write { db in
      try db.execute(
        sql:
          "UPDATE group_remove_outbox SET our_group_did = :to WHERE group_id = :groupId AND our_group_did = :from",
        arguments: ["groupId": groupId, "from": from, "to": to])
    }
  }
}
