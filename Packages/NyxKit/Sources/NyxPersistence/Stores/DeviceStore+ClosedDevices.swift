import GRDB

/// The linked devices of peers the mediator answered as closed, one `closed-device:<did>` row of
/// `sync_revs` each. It is not `devices.retired_at`, which would refuse the next list that names
/// the device.
extension DeviceStore {
  private static var closedPrefix: String { "closed-device:" }

  public func noteClosed(_ did: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)",
        arguments: [Self.closedPrefix + did])
    }
  }

  public func isClosed(_ did: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM sync_revs WHERE key = ?)",
        arguments: [Self.closedPrefix + did]) ?? false
    }
  }

  public func closedDids() async throws -> Set<String> {
    try await database.read { db in
      try Set(
        String.fetchAll(
          db,
          sql: """
            SELECT substr(key, length(:prefix) + 1) FROM sync_revs \
            WHERE substr(key, 1, length(:prefix)) = :prefix
            """,
          arguments: ["prefix": Self.closedPrefix]))
    }
  }

  /// Whether a device of `root` is marked closed.
  public func hasClosed(root: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS (SELECT 1 FROM sync_revs WHERE key IN \
          (SELECT ? || device_did FROM devices WHERE root_did = ?))
          """, arguments: [Self.closedPrefix, root]) ?? false
    }
  }

  /// A list of `root` was applied, or the root sent the one we hold: it says what its devices are, whatever the mediator said
  /// before.
  public func forgetClosed(root: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE key IN \
          (SELECT ? || device_did FROM devices WHERE root_did = ?)
          """,
        arguments: [Self.closedPrefix, root])
    }
  }
}
