import GRDB

/// The group invite operations of the app's database: nyx-android's `GroupInviteDao`, one method
/// per DAO method, with its SQL.
///
/// Handles both outgoing invites (we send) and incoming invites (we receive). Used for tracking
/// invite nonces for validation when accepts are received.
///
/// Each write is a transaction of its own, or part of the `GRDBTransactionRunner` transaction the
/// caller runs in. The stream is Room's `Flow`: a `ValueObservation` that gives the query's result
/// now and again after each commit that changes what it read, and fails with the query's error.
public struct GroupInviteStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Follows a contact whose chat moved from `from` to `to`: the accepted invites that tie a group
  /// member to the contact by `from` tie them by `to` instead, so the member keeps the chat, the
  /// picture and the colour of the contact.
  public func repointPairwise(from: String, to: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_invites SET invitee_pairwise_did = :to \
          WHERE invitee_pairwise_did = :from AND accepter_group_did IS NOT NULL
          """,
        arguments: ["from": from, "to": to])
      try db.execute(
        sql: """
          UPDATE incoming_group_invites SET inviter_pairwise_did = :to \
          WHERE inviter_pairwise_did = :from AND status = 'ACCEPTED'
          """,
        arguments: ["from": from, "to": to])
    }
  }

  // MARK: - Outgoing invites (we sent)

  /// Inserts a new outgoing group invite, in place of any row with its id or its nonce (REPLACE).
  /// Used when we invite someone to a group.
  public func insertGroupInvite(_ invite: GroupInviteRecord) async throws {
    try await database.write { db in try invite.insert(db, onConflict: .replace) }
  }

  /// Inserts several outgoing invites in one transaction, each as `insertGroupInvite(_:)` does.
  public func insertGroupInvites(_ invites: [GroupInviteRecord]) async throws {
    try await database.write { db in
      for invite in invites {
        try invite.insert(db, onConflict: .replace)
      }
    }
  }

  /// Every outgoing invite of a group that waits, for its turn or for its answer, newest first.
  public func getPendingInvitesForGroup(groupId: String) async throws -> [GroupInviteRecord] {
    try await database.read { db in
      try GroupInviteRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM group_invites WHERE group_id = :groupId AND status IN ('PENDING', 'QUEUED') \
          ORDER BY created_at DESC
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// The outgoing invites that wait for their turn, oldest first.
  public func getQueuedInvites() async throws -> [GroupInviteRecord] {
    try await database.read { db in
      try GroupInviteRecord.fetchAll(
        db, sql: "SELECT * FROM group_invites WHERE status = 'QUEUED' ORDER BY created_at")
    }
  }

  /// The invite with `nonce` is about to leave: it waits for its answer from now.
  ///
  /// - Returns: false when it waited for no turn any more, such as one a leave cancelled.
  public func markSending(nonce: String) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE group_invites SET status = 'PENDING' WHERE nonce = ? AND status = 'QUEUED'",
        arguments: [nonce])
      return db.changesCount > 0
    }
  }

  /// Drops the invite with `nonce` if it never left.
  public func dropQueuedInvite(nonce: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_invites WHERE nonce = ? AND status = 'QUEUED'", arguments: [nonce])
    }
  }

  /// Whether an outgoing invite of `groupId` that was out by `writtenAt` still waits for its
  /// answer.
  public func hasPendingInviteBy(groupId: String, writtenAt: Int64) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS(SELECT 1 FROM group_invites WHERE group_id = :groupId AND status =           'PENDING' AND created_at <= :writtenAt)
          """,
        arguments: ["groupId": groupId, "writtenAt": writtenAt]) ?? false
    }
  }

  /// Every outgoing invite of a group (any status), newest first.
  public func getAllInvitesForGroup(groupId: String) async throws -> [GroupInviteRecord] {
    try await database.read { db in
      try GroupInviteRecord.fetchAll(
        db, sql: "SELECT * FROM group_invites WHERE group_id = :groupId ORDER BY created_at DESC",
        arguments: ["groupId": groupId])
    }
  }

  /// The outgoing invite with `nonce`. Used to validate `group-invite-accept` messages.
  public func findInviteByNonce(_ nonce: String) async throws -> GroupInviteRecord? {
    try await database.read { db in
      try GroupInviteRecord.fetchOne(
        db, sql: "SELECT * FROM group_invites WHERE nonce = :nonce", arguments: ["nonce": nonce])
    }
  }

  /// The outgoing invite with `nonce` in `groupId` that an accept can still answer: one that is
  /// PENDING, or one our own leave CANCELLED, whose accepter is then owed our `group-leave`. More
  /// strict validation for accepts.
  public func findAnswerableInvite(nonce: String, groupId: String) async throws
    -> GroupInviteRecord?
  {
    try await database.read { db in
      try GroupInviteRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM group_invites WHERE nonce = :nonce AND group_id = :groupId AND status IN \
          ('PENDING', 'CANCELLED')
          """,
        arguments: ["nonce": nonce, "groupId": groupId])
    }
  }

  /// Sets the status of the invite with `nonce` (used when accepting).
  public func updateInviteStatusByNonce(nonce: String, status: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE group_invites SET status = :status WHERE nonce = :nonce",
        arguments: ["status": status, "nonce": nonce])
    }
  }

  /// Records the group DID the accept of the invite with `nonce` came from
  /// (`docs/protocols/groups.md`, "Creating and joining"). Written once: an invite that already
  /// names an accepter keeps it.
  ///
  /// - Returns: 1 when the link was written, 0 when the invite is gone or already names one.
  @discardableResult
  public func recordAccepterGroupDid(nonce: String, accepterGroupDid: String) async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_invites SET accepter_group_did = :accepterGroupDid WHERE nonce = :nonce AND \
          accepter_group_did IS NULL
          """,
        arguments: ["accepterGroupDid": accepterGroupDid, "nonce": nonce])
      return db.changesCount
    }
  }

  /// Whether linking `pairwiseDid` to `groupDid` in `groupId` would contradict a link this device
  /// already holds for that group: `groupDid` answered one of our invites to another contact, an
  /// invite of ours to `pairwiseDid` was answered from another group DID, or an invite to us named
  /// `groupDid` as the group DID of another contact, or named another group DID for
  /// `pairwiseDid`. Invites of every status count.
  ///
  /// Another group DID of `pairwiseDid`'s whose membership in `groupId` ended here (its member row
  /// is a tombstone) contradicts nothing: a contact who left or was removed and is invited again
  /// joins under a new group DID (`docs/protocols/groups.md`). A group DID stays one
  /// contact's for good, so `groupDid` answering for another contact always counts.
  public func isLinkContradicted(groupId: String, pairwiseDid: String, groupDid: String)
    async throws -> Bool
  {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS(SELECT 1 FROM group_invites WHERE group_id = :groupId AND \
          accepter_group_did IS NOT NULL AND ((accepter_group_did = :groupDid AND \
          invitee_pairwise_did != :pairwiseDid) OR (invitee_pairwise_did = :pairwiseDid AND \
          accepter_group_did != :groupDid AND NOT EXISTS(SELECT 1 FROM group_members AS ended \
          WHERE ended.group_id = :groupId AND ended.group_did = group_invites.accepter_group_did \
          AND ended.left_at IS NOT NULL)))) OR EXISTS(SELECT 1 FROM incoming_group_invites WHERE \
          group_id = :groupId AND ((inviter_group_did = :groupDid AND inviter_pairwise_did != \
          :pairwiseDid) OR (inviter_pairwise_did = :pairwiseDid AND inviter_group_did != :groupDid \
          AND NOT EXISTS(SELECT 1 FROM group_members AS ended WHERE ended.group_id = :groupId AND \
          ended.group_did = incoming_group_invites.inviter_group_did AND ended.left_at IS NOT \
          NULL))))
          """,
        arguments: ["groupId": groupId, "pairwiseDid": pairwiseDid, "groupDid": groupDid])
        ?? false
    }
  }

  /// Marks every waiting invite of a group CANCELLED: we left the group they invite into.
  public func cancelPendingInvitesForGroup(groupId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_invites SET status = 'CANCELLED' WHERE group_id = :groupId AND status IN \
          ('PENDING', 'QUEUED')
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// Deletes every outgoing invite of a group.
  public func deleteInvitesForGroup(groupId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM group_invites WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
    }
  }

  // MARK: - Incoming invites (we received)

  /// Inserts an incoming group invite, in place of any row with its id (REPLACE). Used when we
  /// receive an invite from someone.
  public func insertIncomingInvite(_ invite: IncomingGroupInviteRecord) async throws {
    try await database.write { db in try invite.insert(db, onConflict: .replace) }
  }

  /// Every pending incoming invite, newest first, now and on every change. For UI observation.
  public func getPendingIncomingInvites() -> AsyncThrowingStream<
    [IncomingGroupInviteRecord], any Error
  > {
    database.observe { db in
      try IncomingGroupInviteRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM incoming_group_invites WHERE status IN ('PENDING', 'REVIVED') ORDER BY received_at DESC
          """)
    }
  }

  /// Every pending incoming invite (snapshot), newest first.
  public func getPendingIncomingInvitesSnapshot() async throws -> [IncomingGroupInviteRecord] {
    try await database.read { db in
      try IncomingGroupInviteRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM incoming_group_invites WHERE status IN ('PENDING', 'REVIVED') ORDER BY received_at DESC
          """)
    }
  }

  /// The incoming invite with `inviteId`.
  public func getIncomingInviteById(_ inviteId: String) async throws -> IncomingGroupInviteRecord? {
    try await database.read { db in
      try IncomingGroupInviteRecord.fetchOne(
        db, sql: "SELECT * FROM incoming_group_invites WHERE id = :inviteId",
        arguments: ["inviteId": inviteId])
    }
  }

  /// The incoming invite with `nonce` in `groupId`. Used to check if we've already received this
  /// invite.
  public func findIncomingInvite(nonce: String, groupId: String) async throws
    -> IncomingGroupInviteRecord?
  {
    try await database.read { db in
      try IncomingGroupInviteRecord.fetchOne(
        db,
        sql: "SELECT * FROM incoming_group_invites WHERE nonce = :nonce AND group_id = :groupId",
        arguments: ["nonce": nonce, "groupId": groupId])
    }
  }

  /// The row of the invite to `groupId` from the group DID `inviterGroupDid`: one that waits
  /// first, the newest of those, then the newest of any.
  public func incomingInviteId(groupId: String, inviterGroupDid: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db,
        sql: """
          SELECT id FROM incoming_group_invites WHERE group_id = :groupId AND inviter_group_did = :did \
          ORDER BY status IN ('PENDING', 'REVIVED') DESC, received_at DESC LIMIT 1
          """,
        arguments: ["groupId": groupId, "did": inviterGroupDid])
    }
  }

  /// The invites to a group that we accepted: the one we joined through, and every later invite to
  /// the same group, which is stored as accepted on arrival. Each names its inviter's pairwise DID
  /// and the group DID they invited us from.
  public func getAcceptedIncomingInvites(groupId: String) async throws
    -> [IncomingGroupInviteRecord]
  {
    try await database.read { db in
      try IncomingGroupInviteRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM incoming_group_invites WHERE group_id = :groupId AND status = 'ACCEPTED'
          """,
        arguments: ["groupId": groupId])
    }
  }

  /// Sets the status of the incoming invite with `inviteId`.
  public func updateIncomingInviteStatus(inviteId: String, status: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE incoming_group_invites SET status = :status WHERE id = :inviteId",
        arguments: ["status": status, "inviteId": inviteId])
    }
  }

  /// Deletes every incoming invite of a group.
  public func deleteIncomingInvitesForGroup(groupId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM incoming_group_invites WHERE group_id = :groupId",
        arguments: ["groupId": groupId])
    }
  }
}
