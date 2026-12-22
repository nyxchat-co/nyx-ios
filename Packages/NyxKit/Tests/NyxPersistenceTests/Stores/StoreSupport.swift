import Foundation
import GRDB
import Testing

@testable import NyxPersistence

/// A database of its own for one test, opened through `NyxDatabase` with
/// `FakeDatabasePassphraseProvider` (`openDatabase(in:)`), and the stores over it. Closed when
/// released.
final class StoreDatabase: Sendable {
  let directory: TestDirectory
  let database: NyxDatabase

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
  }

  deinit {
    try? database.close()
  }

  var contacts: ContactStore { ContactStore(database: database) }
  var conversations: ConversationStore { ConversationStore(database: database) }
  var messages: MessageStore { MessageStore(database: database) }
  var inboxJournal: InboxJournalStore { InboxJournalStore(database: database) }
  var pendingInvitations: PendingInvitationStore { PendingInvitationStore(database: database) }
  var attachments: AttachmentStore { AttachmentStore(database: database) }
  var hiddenCodes: HiddenCodeStore { HiddenCodeStore(database: database) }
  var account: AccountStore { AccountStore(database: database) }
  var calls: GRDBCallStore { GRDBCallStore(database: database) }
  var groupCalls: GRDBGroupCallStore { GRDBGroupCallStore(database: database) }
  var pay: PayStore { PayStore(database: database) }

  /// Writes a `group_members` row with raw SQL: the group member store is not ported yet.
  func insertGroupMember(
    groupId: String,
    groupDid: String,
    displayName: String = "Alice",
    isSelf: Bool,
    addedAt: Int64,
    leftAt: Int64? = nil
  ) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO group_members (group_id, group_did, display_name, is_self, added_at, \
          added_by_did, left_at) VALUES (?, ?, ?, ?, ?, NULL, ?)
          """,
        arguments: [groupId, groupDid, displayName, isSelf, addedAt, leftAt])
    }
  }

  /// What SQLite's `typeof` gives for `column` of the rows of `table` that `condition` selects.
  func storageClasses(_ table: String, _ column: String, where condition: String = "1")
    async throws -> [String]
  {
    try await database.read { db in
      try String.fetchAll(db, sql: "SELECT typeof(\(column)) FROM \(table) WHERE \(condition)")
    }
  }
}

/// The values of `stream` read through `iterator` until one satisfies `condition`, which is
/// returned; nil when the stream ends first. A stream may give a value more than once, so a test
/// that waits for a change reads past repeats; the suite's time limit fails a test whose value
/// never comes.
func next<Element>(
  _ iterator: inout AsyncThrowingStream<Element, any Error>.Iterator,
  where condition: (Element) -> Bool
) async throws -> Element? {
  while let value = try await iterator.next() {
    if condition(value) { return value }
  }
  return nil
}

/// The error `body` throws, or nil when it returns.
func thrownError(_ body: () async throws -> Void) async -> (any Error)? {
  do {
    try await body()
    return nil
  } catch {
    return error
  }
}

/// The extended result code of `error` when it is a GRDB `DatabaseError`.
func extendedCode(_ error: (any Error)?) -> ResultCode? {
  (error as? DatabaseError)?.extendedResultCode
}
