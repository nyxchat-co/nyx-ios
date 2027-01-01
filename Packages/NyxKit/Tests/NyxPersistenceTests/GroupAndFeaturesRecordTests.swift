import Foundation
import GRDB
import NyxFixtures
import Testing

@testable import NyxPersistence

/// The group and feature records against Room's schema 38 (`room_38.json`) and a real database
/// of the app's schema: each record's properties are the entity's fields and its columns the entity's
/// columns, in Room's order; every column goes in and comes back out as it was, stored under its
/// column's type, NULL only in a nullable column; and a record's description names no id, DID or
/// name.
@Suite(.timeLimit(.minutes(1)))
struct GroupAndFeaturesRecordTests {
  private let directory: TestDirectory
  private let database: NyxDatabase

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
  }

  @Test("GroupMemberRecord is group_members, every column round-tripped")
  func groupMember() async throws {
    let full = GroupMemberRecord(
      groupId: "group-uuid-1", groupDid: "did:key:zBob", displayName: "Bobo", isSelf: true,
      addedAt: 1_700_000_000_001, addedByDid: "did:key:zAdder", leftAt: 1_700_000_000_002,
      leftReason: "REMOVED", adminDid: "did:key:zAdmin", nameRev: 1_764_930_000_000)
    let minimal = GroupMemberRecord(
      groupId: "group-uuid-1", groupDid: "did:key:zBob", displayName: "", addedAt: 0)

    try await checkRecord(
      full, minimal: minimal, columns: GroupMemberRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: [])
  }

  @Test("GroupInviteRecord is group_invites, every column round-tripped")
  func groupInvite() async throws {
    let full = GroupInviteRecord(
      id: "invite-1", groupId: "group-uuid-1", inviteePairwiseDid: "did:key:zInvitee",
      inviterGroupDid: "did:key:zInviter", nonce: "nonce-1", contactName: "Ana",
      createdAt: 1_700_000_000_001, status: "ACCEPTED", accepterGroupDid: "did:key:zAccepter")
    var minimal = full
    minimal.accepterGroupDid = nil

    try await checkRecord(
      full, minimal: minimal, columns: GroupInviteRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: ["status"])
  }

  @Test("IncomingGroupInviteRecord is incoming_group_invites, every column round-tripped")
  func incomingGroupInvite() async throws {
    let full = IncomingGroupInviteRecord(
      id: "incoming-1", groupId: "group-uuid-1", inviterGroupDid: "did:key:zInviter",
      inviterPairwiseDid: "did:key:zInviterPairwise", inviterName: "Bojan", groupName: "Crew",
      nonce: "nonce-1", receivedAt: 1_700_000_000_001, status: "REJECTED",
      adminDid: "did:key:zAdmin", rk: "ik.otk", timerSecs: 3_600, timerRev: 9_007_199_254_740_991)
    var minimal = full
    minimal.groupName = nil
    minimal.adminDid = nil
    minimal.rk = nil
    minimal.timerSecs = nil
    minimal.timerRev = nil

    try await checkRecord(
      full, minimal: minimal,
      columns: IncomingGroupInviteRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: ["status"])
  }

  @Test("GroupInviteAnswerOutboxRecord is group_invite_answer_outbox, every column round-tripped")
  func groupInviteAnswerOutbox() async throws {
    let row = GroupInviteAnswerOutboxRecord(
      groupId: "group-uuid-1", nonce: "nonce-1", inviterGroupDid: "did:key:zInviter",
      ourGroupDid: "did:key:zOurs", ourPairwiseDid: "did:key:zOurPairwise",
      queuedAt: 1_700_000_000_001)

    try await checkRecord(
      row, minimal: row, columns: GroupInviteAnswerOutboxRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: [])
  }

  @Test("GroupLeaveOutboxRecord is group_leave_outbox, every column round-tripped")
  func groupLeaveOutbox() async throws {
    let row = GroupLeaveOutboxRecord(
      groupId: "group-uuid-1", recipientDid: "did:key:zBob", ourGroupDid: "did:key:zOurs",
      queuedAt: 1_700_000_000_001, erase: true, successorDid: "did:key:zCarol")
    var minimal = row
    minimal.successorDid = nil

    try await checkRecord(
      row, minimal: minimal, columns: GroupLeaveOutboxRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: [])
  }

  @Test("GroupPendingRemovalRecord is group_pending_removals, every column round-tripped")
  func groupPendingRemoval() async throws {
    let row = GroupPendingRemovalRecord(
      id: 7, groupId: "group-uuid-1", senderDid: "did:key:zSender", removedDid: "did:key:zRemoved",
      receivedAt: 1_700_000_000_001)
    // An id of 0 is the one SQLite picks, the next after the 7 just deleted
    var picked = row
    picked.id = 0
    var read = row
    read.id = 8

    try await checkRecord(
      row, minimal: picked, minimalReadsBack: read,
      columns: GroupPendingRemovalRecord.CodingKeys.allCases.map(\.rawValue), describedBy: [])
  }

  @Test("GroupRemoveOutboxRecord is group_remove_outbox, every column round-tripped")
  func groupRemoveOutbox() async throws {
    let row = GroupRemoveOutboxRecord(
      groupId: "group-uuid-1", removedDid: "did:key:zRemoved", recipientDid: "did:key:zBob",
      ourGroupDid: "did:key:zOurs", queuedAt: 1_700_000_000_001)

    try await checkRecord(
      row, minimal: row, columns: GroupRemoveOutboxRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: [])
  }

  @Test("GroupRosterOutboxRecord is group_roster_outbox, every column round-tripped")
  func groupRosterOutbox() async throws {
    let row = GroupRosterOutboxRecord(
      groupId: "group-uuid-1", recipientDid: "did:key:zBob", queuedAt: 1_700_000_000_001)

    try await checkRecord(
      row, minimal: row, columns: GroupRosterOutboxRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: [])
  }

  @Test("EndedGroupMembershipRecord is ended_group_memberships, every column round-tripped")
  func endedGroupMembership() async throws {
    let full = EndedGroupMembershipRecord(
      ourGroupDid: "did:key:zOurs", groupId: "group-uuid-1", reason: "REMOVED",
      endedAt: 1_700_000_000_001, keysDeletedAt: 1_700_000_000_002)
    var minimal = full
    minimal.keysDeletedAt = nil

    try await checkRecord(
      full, minimal: minimal,
      columns: EndedGroupMembershipRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: ["reason"])
  }

  @Test("WhistleFeaturesRecord is whistle_features, every column round-tripped")
  func whistleFeatures() async throws {
    try await database.write { db in try insertConversation(db, id: "whistle-uuid-1") }
    let row = WhistleFeaturesRecord(
      conversationId: "whistle-uuid-1", supportsAttachments: true, receive: #"["image","file"]"#,
      maxBytes: 26_214_400)

    try await checkRecord(
      row, minimal: row, columns: WhistleFeaturesRecord.CodingKeys.allCases.map(\.rawValue),
      describedBy: ["receive"])
  }

  @Test("a false Bool is stored as 0 and read back")
  func falseBools() async throws {
    try await database.write { db in try insertConversation(db, id: "whistle-uuid-1") }
    let member = GroupMemberRecord(
      groupId: "group-uuid-1", groupDid: "did:key:zBob", displayName: "Bobo", isSelf: false,
      addedAt: 1)
    let whistle = WhistleFeaturesRecord(
      conversationId: "whistle-uuid-1", supportsAttachments: false, receive: "[]", maxBytes: 0)

    let stored = try await database.write { db in
      try member.insert(db)
      try whistle.insert(db)
      return [
        try Int.fetchOne(db, sql: "SELECT is_self FROM group_members"),
        try Int.fetchOne(db, sql: "SELECT supports_attachments FROM whistle_features"),
      ]
    }

    #expect(stored == [0, 0])
    #expect(try await database.read { db in try GroupMemberRecord.fetchOne(db) } == member)
    #expect(try await database.read { db in try WhistleFeaturesRecord.fetchOne(db) } == whistle)
  }

  // MARK: - Support

  /// One field of a Room entity, as `room_38.json` lists it.
  private struct RoomField: Equatable {
    let fieldPath: String
    let columnName: String
    let affinity: String
    let notNull: Bool
  }

  /// Checks `Record` against its Room entity and the real database: its properties and
  /// `columns` are the entity's fields, in order; `full` (every optional set) and `minimal` (every
  /// optional nil) each go in and come back as `minimalReadsBack` (or as they went in) with every
  /// column stored under its affinity, NULL only where the entity allows it; and the descriptions
  /// name none of the record's text but the properties in `describedBy`.
  private func checkRecord<Record>(
    _ full: Record,
    minimal: Record,
    minimalReadsBack: Record? = nil,
    columns: [String],
    describedBy: Set<String>
  ) async throws
  where
    Record: FetchableRecord & PersistableRecord & Equatable & Sendable
      & CustomStringConvertible & CustomDebugStringConvertible
  {
    let table = Record.databaseTableName
    let fields = try Self.roomFields(of: table)
    #expect(Mirror(reflecting: full).children.compactMap(\.label) == fields.map(\.fieldPath))
    #expect(columns == fields.map(\.columnName))
    let tableColumns = try await database.read { db in try db.columns(in: table).map(\.name) }
    #expect(tableColumns == columns)

    for (written, expected, filled) in [
      (full, full, true), (minimal, minimalReadsBack ?? minimal, false),
    ] {
      let (read, types) = try await database.write { db in
        try db.execute(sql: "DELETE FROM \(table)")
        try written.insert(db)
        let typeList = columns.map { "typeof(\($0))" }.joined(separator: ", ")
        let row = try #require(try Row.fetchOne(db, sql: "SELECT \(typeList) FROM \(table)"))
        return (
          try Record.fetchAll(db, sql: "SELECT * FROM \(table)"),
          (0..<columns.count).map { row[$0] as String }
        )
      }
      #expect(read == [expected])
      #expect(
        types
          == fields.map { field in
            filled || field.notNull ? field.affinity.lowercased() : "null"
          })
    }

    for record in [full, minimal] {
      #expect(String(reflecting: record) == record.description)
      // A cast of an optional's value to String unwraps it, and fails for nil
      let texts = Mirror(reflecting: record).children.compactMap { child -> String? in
        guard let label = child.label, !describedBy.contains(label) else { return nil }
        return child.value as? String
      }
      for text in texts where !text.isEmpty {
        #expect(!record.description.contains(text), "\(Record.self) describes a value")
      }
    }
  }

  /// The fields of `table`'s entity in Room's schema 37, in Room's order, without the columns iOS keeps in a table of its own
  /// (`SchemaParityTests.columnsOnlyInRoom`).
  private static func roomFields(of table: String) throws -> [RoomField] {
    let root = try #require(
      try JSONSerialization.jsonObject(with: Fixtures.data("room_38.json")) as? [String: Any])
    let database = try #require(root["database"] as? [String: Any])
    let entities = try #require(database["entities"] as? [[String: Any]])
    let entity = try #require(entities.first { $0["tableName"] as? String == table })
    let fields = try #require(entity["fields"] as? [[String: Any]])
    let kept = fields.filter {
      SchemaParityTests.columnsOnlyInRoom[table]?[$0["columnName"] as? String ?? ""] == nil
    }
    return try kept.map { field in
      RoomField(
        fieldPath: try #require(field["fieldPath"] as? String),
        columnName: try #require(field["columnName"] as? String),
        affinity: try #require(field["affinity"] as? String),
        notNull: field["notNull"] as? Bool ?? false)
    }
  }
}
