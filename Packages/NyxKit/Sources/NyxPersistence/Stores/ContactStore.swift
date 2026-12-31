import GRDB

/// The contacts of the encrypted database: nyx-android's `ContactDao`
/// (`data/local/database/dao/ContactDao.kt`), one method per DAO method, with its SQL.
///
/// Reads and writes run through `NyxDatabase`, so they join a transaction of
/// `GRDBTransactionRunner` that the calling task runs in; `getAllContacts()` is a stream
/// (`StoreObservation`).
public struct ContactStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Inserts `contact`, replacing a contact with the same id, or with the same DID, which is
  /// unique (`INSERT OR REPLACE`).
  public func insertContact(_ contact: ContactRecord) async throws {
    try await database.write { db in try contact.insert(db, onConflict: .replace) }
  }

  /// Inserts `contacts` as `insertContact(_:)` does each, in one transaction.
  public func insertContacts(_ contacts: [ContactRecord]) async throws {
    try await database.write { db in
      for contact in contacts { try contact.insert(db, onConflict: .replace) }
    }
  }

  /// Writes every column of `contact` to the row with its id; no row changes when there is none.
  public func updateContact(_ contact: ContactRecord) async throws {
    try await database.write { db in _ = try contact.updateRow(db) }
  }

  /// Sets the nickname of the contact `contactId`, or clears it with nil. Nothing changes when
  /// there is no such contact.
  public func setNickname(contactId: String, nickname: String?) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE contacts SET nickname = :nickname WHERE id = :contactId",
        arguments: ["nickname": nickname, "contactId": contactId])
    }
  }

  /// Gives the contact `contactId` the nickname of the contact `from`, unless it has its own.
  public func takeNickname(from: String, contactId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE contacts SET nickname = (SELECT nickname FROM contacts WHERE id = :from) \
          WHERE id = :contactId AND nickname IS NULL
          """,
        arguments: ["from": from, "contactId": contactId])
    }
  }

  /// Sets the name the contact with `did` chose for itself.
  public func setDisplayNameByDid(_ did: String, displayName: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE contacts SET display_name = :displayName WHERE did = :did",
        arguments: ["displayName": displayName, "did": did])
    }
  }

  /// Deletes the row with `contact`'s id.
  public func deleteContact(_ contact: ContactRecord) async throws {
    try await database.write { db in _ = try contact.delete(db) }
  }

  /// Every contact, ordered by display name, read again whenever they change, leaving out the
  /// contact of a hidden conversation: a contact is filed under its conversation's id, so the row
  /// follows the conversation's flag.
  public func getAllContacts() -> AsyncThrowingStream<[ContactRecord], any Error> {
    database.observe { db in
      try ContactRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM contacts WHERE id NOT IN (SELECT id FROM conversations WHERE is_hidden = 1) \
          ORDER BY display_name ASC
          """)
    }
  }

  /// The contact with `contactId`, or nil.
  public func getContactById(_ contactId: String) async throws -> ContactRecord? {
    try await database.read { db in
      try ContactRecord.fetchOne(
        db, sql: "SELECT * FROM contacts WHERE id = :contactId",
        arguments: ["contactId": contactId])
    }
  }

  /// The contact with `did`, or nil.
  public func getContactByDid(_ did: String) async throws -> ContactRecord? {
    try await database.read { db in
      try ContactRecord.fetchOne(
        db, sql: "SELECT * FROM contacts WHERE did = :did", arguments: ["did": did])
    }
  }

  /// The contacts whose display name or nickname contains `searchQuery` (`nyx_contains`, see
  /// `DatabaseFunction.nyxContains`), ordered by display name; a blank query gives every contact.
  /// The contact of a hidden conversation is left out, as `getAllContacts()` leaves it.
  public func searchContacts(_ searchQuery: String) async throws -> [ContactRecord] {
    try await database.read { db in
      try ContactRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM contacts WHERE id NOT IN (SELECT id FROM conversations WHERE is_hidden = 1) \
          AND (trim(:searchQuery) = '' OR nyx_contains(display_name, :searchQuery) \
          OR nyx_contains(nickname, :searchQuery)) \
          ORDER BY display_name ASC
          """,
        arguments: ["searchQuery": searchQuery])
    }
  }

  /// The contacts the user has named, by contact id, so a write that replaces a row can keep its
  /// nickname.
  public func getContactsWithNickname() async throws -> [ContactRecord] {
    try await database.read { db in
      try ContactRecord.fetchAll(db, sql: "SELECT * FROM contacts WHERE nickname IS NOT NULL")
    }
  }

  /// The contacts with one of `contactIds`, ordered by display name: the selected contacts of a
  /// group chat.
  public func getContactsByIds(_ contactIds: [String]) async throws -> [ContactRecord] {
    try await database.read { db in
      let ids = SQLListParameter("contactIds", contactIds)
      return try ContactRecord.fetchAll(
        db,
        sql: "SELECT * FROM contacts WHERE id IN (\(ids.placeholders)) ORDER BY display_name ASC",
        arguments: ids.arguments)
    }
  }

  /// The contacts with one of `dids`, ordered by display name: a conversation's participants.
  public func getContactsByDids(_ dids: [String]) async throws -> [ContactRecord] {
    try await database.read { db in
      let list = SQLListParameter("dids", dids)
      return try ContactRecord.fetchAll(
        db,
        sql: "SELECT * FROM contacts WHERE did IN (\(list.placeholders)) ORDER BY display_name ASC",
        arguments: list.arguments)
    }
  }

  /// Whether a contact has `did`, checked before a contact is added.
  public func contactExistsByDid(_ did: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT COUNT(*) > 0 FROM contacts WHERE did = :did", arguments: ["did": did])
        ?? false
    }
  }

  /// The number of contacts.
  public func getContactCount() async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM contacts") ?? 0
    }
  }

  /// Deletes the contact with `did`.
  public func deleteContactByDid(_ did: String) async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM contacts WHERE did = :did", arguments: ["did": did])
    }
  }

  /// Deletes the contact filed under `contactId`.
  ///
  /// A contact's id is the conversation it was derived from, so this is how a deleted conversation
  /// takes its contact with it instead of leaving a row that opens nothing.
  public func deleteContactById(_ contactId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM contacts WHERE id = :contactId", arguments: ["contactId": contactId])
    }
  }
}
