import Foundation
import GRDB
import Testing

@testable import NyxPersistence

/// `GroupRemoveOutboxStore` on a real database: the order the reconnect sweep walks the
/// groups in, the IGNORE that keeps the first row of an owed removal, the key that tells removals
/// apart by the member removed and the recipient, and the count a remove reports.
///
/// nyx-android has no `GroupRemoveOutboxDaoTest`; these follow `GroupLeaveOutboxDaoTest`, whose
/// DAO this one mirrors.
@Suite(.timeLimit(.minutes(1)))
struct GroupRemoveOutboxStoreTests {
  private static let groupId = "group-uuid-1"
  private static let otherGroupId = "group-uuid-2"
  private static let ourGroupDid = "did:key:zOurGroupDid000000000"
  private static let ourLaterGroupDid = "did:key:zOurGroupDid111111111"
  private static let bobGroupDid = "did:key:zBobGroupDid000000000"
  private static let carolGroupDid = "did:key:zCarolGroupDid00000000"
  private static let daveGroupDid = "did:key:zDaveGroupDid000000000"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let outboxStore: GroupRemoveOutboxStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    outboxStore = GroupRemoveOutboxStore(database: database)
  }

  @Test("lists the groups by their oldest queued row first, each once")
  func listsGroupsByTheirOldestRow() async throws {
    try await outboxStore.enqueue([
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 2_000),
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.daveGroupDid, queuedAt: 5_000),
      row(Self.otherGroupId, removed: Self.daveGroupDid, to: Self.bobGroupDid, queuedAt: 1_000),
    ])

    #expect(try await outboxStore.getGroupsWithQueuedRemove() == [Self.otherGroupId, Self.groupId])
  }

  @Test("lists a group's owed removals oldest first")
  func listsTheQueuedRowsOldestFirst() async throws {
    try await outboxStore.enqueue([
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 3_000),
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.daveGroupDid, queuedAt: 1_000),
      row(Self.otherGroupId, removed: Self.daveGroupDid, to: Self.bobGroupDid, queuedAt: 2_000),
    ])

    #expect(
      try await outboxStore.getQueued(groupId: Self.groupId) == [
        row(Self.groupId, removed: Self.carolGroupDid, to: Self.daveGroupDid, queuedAt: 1_000),
        row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 3_000),
      ])
  }

  @Test("keeps the first row when the same removal is queued again for the same recipient")
  func keepsTheFirstRow() async throws {
    try await outboxStore.enqueue([
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 1_000)
    ])

    try await outboxStore.enqueue([
      row(
        Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid,
        ourGroupDid: Self.ourLaterGroupDid, queuedAt: 2_000),
      row(Self.groupId, removed: Self.daveGroupDid, to: Self.bobGroupDid, queuedAt: 2_000),
    ])

    #expect(
      try await outboxStore.getQueued(groupId: Self.groupId) == [
        row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 1_000),
        row(Self.groupId, removed: Self.daveGroupDid, to: Self.bobGroupDid, queuedAt: 2_000),
      ])
  }

  @Test("removes only the removal named, and reports how many rows went")
  func removesOnlyTheOneNamed() async throws {
    try await outboxStore.enqueue([
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 1_000),
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.daveGroupDid, queuedAt: 1_000),
      row(Self.groupId, removed: Self.daveGroupDid, to: Self.bobGroupDid, queuedAt: 1_000),
      row(Self.otherGroupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 1_000),
    ])

    let removed = try await outboxStore.remove(
      groupId: Self.groupId, removedDid: Self.carolGroupDid, recipientDid: Self.bobGroupDid)
    let removedAgain = try await outboxStore.remove(
      groupId: Self.groupId, removedDid: Self.carolGroupDid, recipientDid: Self.bobGroupDid)

    #expect(removed == 1)
    #expect(removedAgain == 0)
    #expect(
      try await outboxStore.getQueued(groupId: Self.groupId).map(\.recipientDid).sorted() == [
        Self.bobGroupDid, Self.daveGroupDid,
      ])
    #expect(try await outboxStore.getQueued(groupId: Self.otherGroupId).count == 1)
  }

  @Test("hasQueuedFrom says whether any group still owes a removal from that DID")
  func hasQueuedFrom() async throws {
    try await outboxStore.enqueue([
      row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 1_000)
    ])

    #expect(try await outboxStore.hasQueuedFrom(ourGroupDid: Self.ourGroupDid))
    #expect(!(try await outboxStore.hasQueuedFrom(ourGroupDid: Self.ourLaterGroupDid)))

    try await outboxStore.remove(
      groupId: Self.groupId, removedDid: Self.carolGroupDid, recipientDid: Self.bobGroupDid)
    #expect(!(try await outboxStore.hasQueuedFrom(ourGroupDid: Self.ourGroupDid)))
  }

  @Test("an enqueue that fails writes none of its rows")
  func enqueueIsOneTransaction() async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER refuse_dave BEFORE INSERT ON group_remove_outbox \
          WHEN NEW.removed_did = 'did:key:zDaveGroupDid000000000' BEGIN SELECT RAISE(ABORT, \
          'refused'); END
          """)
    }

    await #expect(throws: DatabaseError.self) {
      try await outboxStore.enqueue([
        row(Self.groupId, removed: Self.carolGroupDid, to: Self.bobGroupDid, queuedAt: 1_000),
        row(Self.groupId, removed: Self.daveGroupDid, to: Self.bobGroupDid, queuedAt: 2_000),
      ])
    }

    #expect(try await outboxStore.getQueued(groupId: Self.groupId) == [])
  }

  private func row(
    _ groupId: String,
    removed removedDid: String,
    to recipientDid: String,
    ourGroupDid: String = ourGroupDid,
    queuedAt: Int64
  ) -> GroupRemoveOutboxRecord {
    GroupRemoveOutboxRecord(
      groupId: groupId, removedDid: removedDid, recipientDid: recipientDid,
      ourGroupDid: ourGroupDid, queuedAt: queuedAt)
  }
}
