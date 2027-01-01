import Foundation
import GRDB

/// One row of `group_ring_keys`: our key in a group, or a member DID's key and the `n` of our key
/// queued to it, 0 when it is owed ours again.
public struct GroupRingKeyRecord: Sendable, Equatable {
  public let groupId: String
  public let did: String
  public let key: Data?
  public let n: Int64?
  public let sentN: Int64?

  public init(groupId: String, did: String, key: Data?, n: Int64?, sentN: Int64?) {
    self.groupId = groupId
    self.did = did
    self.key = key
    self.n = n
    self.sentN = sentN
  }
}

/// What decides whether a chat's DID takes a ring, as the advertise watch reads it: the chat's
/// mute, hide and block, and for a group the members it has now.
public struct RingFacts: Sendable, Equatable {
  public let conversationId: String
  public let isGroup: Bool
  public let mutedUntil: Int64?
  public let hidden: Bool
  public let blocked: Bool
  public let members: Int

  public init(
    conversationId: String, isGroup: Bool, mutedUntil: Int64?, hidden: Bool, blocked: Bool,
    members: Int
  ) {
    self.conversationId = conversationId
    self.isGroup = isGroup
    self.mutedUntil = mutedUntil
    self.hidden = hidden
    self.blocked = blocked
    self.members = members
  }
}

/// `group_ring_keys` (`docs/protocols/group-calls.md`, "Ring wake"): the key each of our group
/// DIDs is rung with, and the members' keys we ring them with. Never carried in a backup.
public struct GroupRingKeyStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  public func rows(groupId: String) async throws -> [GroupRingKeyRecord] {
    try await database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT * FROM group_ring_keys WHERE group_id = ? ORDER BY did",
        arguments: [groupId]
      ).map(Self.record)
    }
  }

  /// The key `did` holds in `groupId`, ours or a member's; nil when none arrived.
  public func key(groupId: String, did: String) async throws -> Data? {
    try await database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT key FROM group_ring_keys WHERE group_id = ? AND did = ?",
        arguments: [groupId, did])
    }
  }

  /// Our new key in `groupId` under our DID `did`: every member is owed it again.
  public func renew(groupId: String, did: String, key: Data, n: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO group_ring_keys (group_id, did, key, n, sent_n) VALUES (?, ?, ?, ?, NULL) \
          ON CONFLICT(group_id, did) DO UPDATE SET key = excluded.key, n = excluded.n, sent_n = NULL
          """,
        arguments: [groupId, did, key, n])
      try db.execute(
        sql: "UPDATE group_ring_keys SET sent_n = NULL WHERE group_id = ? AND did != ?",
        arguments: [groupId, did])
    }
  }

  /// Our key in `groupId` goes on under a higher `n`. Who was sent it stays known: they hold it
  /// still, and its leaver still gets a new one made.
  public func renumber(groupId: String, did: String, n: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE group_ring_keys SET n = ? WHERE group_id = ? AND did = ?",
        arguments: [n, groupId, did])
    }
  }

  /// Whether the `n` of our key in `groupId` is to be raised now. A note in `sync_revs` keeps when:
  /// `first` after the first look and `next` after each raise, drawn for each group on its own.
  public func takeRaise(
    groupId: String, now: Int64, first: ClosedRange<Int64>, next: ClosedRange<Int64>,
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64
  ) async throws -> Bool {
    try await database.write { db in
      let note = "ring-key:\(groupId)"
      let kept = try Int64.fetchOne(
        db, sql: "SELECT rev FROM sync_revs WHERE key = ?", arguments: [note])
      // A clock set back leaves a time no draw gives
      let due = kept.flatMap { $0 - now <= next.upperBound ? $0 : nil }
      if let due, now < due { return false }
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, ?)",
        arguments: [note, now + draw(due == nil ? first : next)])
      return due != nil
    }
  }

  /// What was queued to `did` was refused: it is owed again. Not NULL, as the member may hold the
  /// key from before, and our key must be made anew when it leaves.
  public func markUnsent(groupId: String, did: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE group_ring_keys SET sent_n = 0 WHERE group_id = ? AND did = ?",
        arguments: [groupId, did])
    }
  }

  public func delete(groupId: String, dids: [String]) async throws {
    guard !dids.isEmpty else { return }
    try await database.write { db in
      for did in dids {
        try db.execute(
          sql: "DELETE FROM group_ring_keys WHERE group_id = ? AND did = ?",
          arguments: [groupId, did])
      }
    }
  }

  /// Our key of `n` was queued to `did`.
  public func markSent(groupId: String, did: String, n: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO group_ring_keys (group_id, did, key, n, sent_n) VALUES (?, ?, NULL, NULL, ?) \
          ON CONFLICT(group_id, did) DO UPDATE SET sent_n = excluded.sent_n
          """,
        arguments: [groupId, did, n])
    }
  }

  /// `did` made a new ratchet session with us: whatever we queued it before is owed again.
  public func clearSent(did: String) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE group_ring_keys SET sent_n = NULL WHERE did = ? AND sent_n IS NOT NULL",
        arguments: [did])
      return db.changesCount > 0
    }
  }

  /// Takes the key of the member DID `did` in `groupId` when `n` is greater than the stored one.
  /// With its first key the DID is owed ours again, as an app too old to have a key of its own
  /// dropped the one it was sent. That is a `sent_n` of 0, which no key has: the row still says
  /// that the DID may hold ours, so ours is made anew when it leaves meanwhile. A later key is
  /// answered with nothing: the answer would tell the member that this phone is on.
  ///
  /// An `n` above `latest`, the highest taken now, is kept as `latest`, and a key kept with a
  /// higher one than that gives way.
  ///
  /// - Returns: whether it was taken.
  public func acceptPeerKey(
    groupId: String, did: String, key: Data, n: Int64, latest: Int64 = .max
  ) async throws -> Bool {
    try await database.write { db in
      // One cut down to `latest` stands over another cut to the same millisecond too
      try db.execute(
        sql: "UPDATE group_ring_keys SET n = 0 WHERE group_id = ? AND did = ? AND n > ?",
        arguments: [groupId, did, n >= latest ? latest - 1 : latest])
      try db.execute(
        sql: """
          INSERT INTO group_ring_keys (group_id, did, key, n, sent_n) VALUES (?, ?, ?, ?, NULL) \
          ON CONFLICT(group_id, did) DO UPDATE SET key = excluded.key, n = excluded.n, \
          sent_n = CASE WHEN sent_n IS NOT NULL AND group_ring_keys.n IS NULL THEN 0 ELSE sent_n END \
          WHERE group_ring_keys.n IS NULL OR group_ring_keys.n < excluded.n
          """,
        arguments: [groupId, did, key, min(n, latest)])
      return db.changesCount > 0
    }
  }

  /// Takes our own keys back, a linked device's under its own DIDs, while their `n` stays, so the
  /// next one is above it.
  ///
  /// - Returns: how many groups had one.
  public func withdraw() async throws -> Int {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE group_ring_keys SET key = NULL WHERE key IS NOT NULL AND did IN (\
          SELECT group_did FROM group_members WHERE is_self = 1 \
          UNION SELECT device_did FROM devices WHERE this_device = 1)
          """)
      return db.changesCount
    }
  }

  /// The group ids and their members, and every device row, after any of them changed: what a
  /// group's recipients are made of.
  public func observeRosters() -> AsyncStream<[String]> {
    stream { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT group_id || ' ' || group_did FROM group_members WHERE left_at IS NULL \
          UNION ALL SELECT root_did || ' ' || device_did || ' ' || IFNULL(retired_at, '') \
          FROM devices ORDER BY 1
          """)
    }
  }

  /// The facts of every active direct chat and group, after any of them changed.
  public func observeRingFacts() -> AsyncStream<[RingFacts]> {
    stream { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT c.id, c.type, c.muted_until, c.is_hidden, c.blocked, \
          (SELECT COUNT(*) FROM group_members m WHERE m.group_id = c.id AND m.left_at IS NULL) \
          AS members FROM conversations c WHERE c.status = 'ACTIVE' AND c.type IN ('DIRECT', 'GROUP') \
          ORDER BY c.id
          """
      ).map { row in
        let type: String = row["type"]
        return RingFacts(
          conversationId: row["id"], isGroup: type == "GROUP", mutedUntil: row["muted_until"],
          hidden: row["is_hidden"], blocked: row["blocked"], members: row["members"])
      }
    }
  }

  private func stream<T: Sendable>(_ value: @escaping @Sendable (Database) throws -> T)
    -> AsyncStream<T>
  {
    let source = database.observe(value)
    return AsyncStream { continuation in
      let task = Task {
        do {
          for try await next in source { continuation.yield(next) }
        } catch {}
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private static func record(_ row: Row) -> GroupRingKeyRecord {
    GroupRingKeyRecord(
      groupId: row["group_id"], did: row["did"], key: row["key"], n: row["n"],
      sentN: row["sent_n"])
  }
}
