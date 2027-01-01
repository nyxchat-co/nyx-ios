import GRDB

/// What Linked devices says of removing a device: nyx-android's `RoomRemovalState`.
extension DeviceStore {
  /// `gives-closings:<own device id>`: a linked device said in its `link-accept` that it gives the
  /// closings of its DIDs.
  static let givesClosingsPrefix = "gives-closings:"

  public func noteGivesClosings(id: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)",
        arguments: [Self.givesClosingsPrefix + id])
    }
  }

  /// The linked devices that answered, gave no closing and never said they give them: removing
  /// one cannot cut it off at the mediator.
  public func uncuttableDevices() async throws -> Set<String> {
    try await database.read { db in
      try Set(
        String.fetchAll(
          db,
          sql: """
            SELECT o.id FROM own_devices o WHERE o.main = 0 AND o.name != '' \
            AND NOT EXISTS (SELECT 1 FROM device_closings c WHERE c.own_device_id = o.id) \
            AND NOT EXISTS (SELECT 1 FROM sync_revs r WHERE r.key = ? || o.id)
            """,
          arguments: [Self.givesClosingsPrefix]))
    }
  }

  /// How many contacts, chat by chat, are still owed the news of a removed device, among the rows
  /// marked `upTo` or lower. A contact is counted by its root alone: what is queued for one of its
  /// own linked devices says nothing of whether the contact knows. A blocked contact is not
  /// counted, and a hidden chat never shows that it exists.
  public func removalsOwed(upTo: Int) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT COUNT(*) FROM message_control_outbox o JOIN conversations c \
          ON c.id = o.conversation_id AND c.blocked = 0 AND c.is_hidden = 0 \
          WHERE o.kind = 'DEVICES' AND o.removal > 0 AND o.removal <= ? \
          AND NOT EXISTS (SELECT 1 FROM devices d \
          WHERE d.device_did = o.recipient_did AND d.root_did <> d.device_did)
          """,
        arguments: [upTo]) ?? 0
    }
  }

  /// Every row of a removal that waits for the next frame goes at once.
  public func tellRemovalsNow() async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE message_control_outbox SET removal = ? WHERE removal = ?",
        arguments: [RemovalTelling.atOnce, RemovalTelling.quiet])
    }
  }

  /// Whether a closing holds at `held` on a mailbox of ours that is not over.
  public func holdsClosings(at held: Int64) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS (SELECT 1 FROM device_closings c JOIN mailboxes m ON m.did = c.via \
          WHERE c.owed_at = ? AND NOT (m.state = 'closed' AND m.close_at = 0))
          """,
        arguments: [held]) ?? false
    }
  }
}
