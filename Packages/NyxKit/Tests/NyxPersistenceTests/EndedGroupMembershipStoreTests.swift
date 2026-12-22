import Foundation
import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// `EndedGroupMembershipStore` on a real database: the IGNORE that keeps the first record
/// of an ended membership, the key deletion recorded once, the clean-up of settled rows of deleted
/// groups, and the removal reads, which look at a group's most recent ended membership only.
///
/// nyx-android has no `EndedGroupMembershipDaoTest`; its DAO is exercised through the group
/// repository's fakes there.
@Suite(.timeLimit(.minutes(1)))
struct EndedGroupMembershipStoreTests {
  private static let groupId = "group-uuid-1"
  private static let otherGroupId = "group-uuid-2"
  private static let ourGroupDid = "did:key:zOurGroupDid000000000"
  private static let ourLaterGroupDid = "did:key:zOurGroupDid111111111"
  private static let ourOtherGroupDid = "did:key:zOurGroupDid222222222"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let store: EndedGroupMembershipStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    store = EndedGroupMembershipStore(database: database)
  }

  @Test("record keeps the first record of a DID's ended membership")
  func recordKeepsTheFirst() async throws {
    let first = try await store.record(ended(Self.ourGroupDid, reason: "LEFT", at: 1_000))
    let again = try await store.record(ended(Self.ourGroupDid, reason: "REMOVED", at: 2_000))

    #expect(first > 0)
    #expect(again == -1)
    #expect(
      try await store.getWithKeysEndedBefore(endedBefore: 10_000) == [
        ended(Self.ourGroupDid, reason: "LEFT", at: 1_000)
      ])
  }

  @Test("getWithKeysEndedBefore lists the rows with keys that ended before the time, oldest first")
  func getWithKeysEndedBefore() async throws {
    try await store.record(ended(Self.ourGroupDid, reason: "LEFT", at: 3_000))
    try await store.record(ended(Self.ourLaterGroupDid, reason: "LEFT", at: 1_000))
    try await store.record(ended(Self.ourOtherGroupDid, groupId: Self.otherGroupId, at: 5_000))
    try await store.record(ended("did:key:zKeysGone", reason: "LEFT", at: 500, keysDeletedAt: 600))

    #expect(
      try await store.getWithKeysEndedBefore(endedBefore: 5_000).map(\.ourGroupDid) == [
        Self.ourLaterGroupDid, Self.ourGroupDid,
      ])
  }

  @Test("markKeysDeleted records the first deletion only, and areKeysDeleted reads it")
  func markKeysDeleted() async throws {
    try await store.record(ended(Self.ourGroupDid, reason: "LEFT", at: 1_000))
    #expect(!(try await store.areKeysDeleted(ourGroupDid: Self.ourGroupDid)))

    let first = try await store.markKeysDeleted(ourGroupDid: Self.ourGroupDid, deletedAt: 2_000)
    let again = try await store.markKeysDeleted(ourGroupDid: Self.ourGroupDid, deletedAt: 3_000)
    let none = try await store.markKeysDeleted(ourGroupDid: Self.ourLaterGroupDid, deletedAt: 2_000)

    #expect(first == 1)
    #expect(again == 0)
    #expect(none == 0)
    #expect(try await store.areKeysDeleted(ourGroupDid: Self.ourGroupDid))
    #expect(!(try await store.areKeysDeleted(ourGroupDid: Self.ourLaterGroupDid)))
    #expect(try await store.getWithKeysEndedBefore(endedBefore: 10_000) == [])
    let keysDeletedAt = try await database.read { db in
      try Int64.fetchOne(db, sql: "SELECT keys_deleted_at FROM ended_group_memberships")
    }
    #expect(keysDeletedAt == 2_000)
  }

  @Test("deleteSettledOfDeletedGroups deletes the rows with deleted keys of deleted groups only")
  func deleteSettledOfDeletedGroups() async throws {
    try await database.write { db in try insertConversation(db, id: Self.otherGroupId) }
    // Keys gone, group deleted: the one row to go
    try await store.record(ended(Self.ourGroupDid, reason: "LEFT", at: 1_000, keysDeletedAt: 2))
    // Keys still in Navia, group deleted
    try await store.record(ended(Self.ourLaterGroupDid, reason: "LEFT", at: 2_000))
    // Keys gone, group still there
    try await store.record(
      ended(Self.ourOtherGroupDid, groupId: Self.otherGroupId, at: 1_000, keysDeletedAt: 2))

    let deleted = try await store.deleteSettledOfDeletedGroups()

    #expect(deleted == 1)
    #expect(!(try await store.areKeysDeleted(ourGroupDid: Self.ourGroupDid)))
    #expect(try await store.areKeysDeleted(ourGroupDid: Self.ourOtherGroupDid))
    #expect(
      try await store.getWithKeysEndedBefore(endedBefore: 10_000).map(\.ourGroupDid) == [
        Self.ourLaterGroupDid
      ])
    #expect(try await store.deleteSettledOfDeletedGroups() == 0)
  }

  @Test("the removal reads name a group whose most recent ended membership is a removal")
  func removalReadsLookAtTheMostRecentRow() async throws {
    // Removed from the first group and never back; removed from the other, then left it later
    try await store.record(ended(Self.ourGroupDid, reason: "REMOVED", at: 1_000))
    try await store.record(ended(Self.ourLaterGroupDid, groupId: Self.otherGroupId, at: 1_000))
    try await store.record(
      ended(Self.ourOtherGroupDid, groupId: Self.otherGroupId, reason: "LEFT", at: 2_000))

    #expect(try await first(store.getGroupsWeWereRemovedFrom()) == [Self.groupId])
    #expect(try await store.wereWeRemovedFrom(groupId: Self.groupId))
    #expect(!(try await store.wereWeRemovedFrom(groupId: Self.otherGroupId)))
    #expect(!(try await store.wereWeRemovedFrom(groupId: "group-uuid-3")))
  }

  @Test("getGroupsWeWereRemovedFrom gives the groups again after each change of the table")
  func removedGroupsStreamFollowsChanges() async throws {
    var updates = store.getGroupsWeWereRemovedFrom().makeAsyncIterator()
    #expect(try await updates.next() == [])

    try await store.record(ended(Self.ourGroupDid, reason: "REMOVED", at: 1_000))
    #expect(try await updates.next() == [Self.groupId])

    // We joined again under another DID and left: the removal is no longer the latest
    try await store.record(ended(Self.ourLaterGroupDid, reason: "LEFT", at: 2_000))
    #expect(try await updates.next() == [])
  }

  @Test("the removed-groups stream ends with the error of its query, never with an empty list")
  func removedGroupsStreamFailsWithItsQuery() async throws {
    try await store.record(ended(Self.ourGroupDid, reason: "REMOVED", at: 1_000))
    var updates = store.getGroupsWeWereRemovedFrom().makeAsyncIterator()
    #expect(try await updates.next() == [Self.groupId])

    // A change the observation sees, after which its query can no longer run
    try await database.write { db in
      try db.execute(sql: "DELETE FROM ended_group_memberships")
      try db.execute(sql: "DROP TABLE ended_group_memberships")
    }

    await #expect(throws: DatabaseError.self) { _ = try await updates.next() }
  }

  private func ended(
    _ ourGroupDid: String,
    groupId: String = groupId,
    reason: String = "REMOVED",
    at endedAt: Int64,
    keysDeletedAt: Int64? = nil
  ) -> EndedGroupMembershipRecord {
    EndedGroupMembershipRecord(
      ourGroupDid: ourGroupDid, groupId: groupId, reason: reason, endedAt: endedAt,
      keysDeletedAt: keysDeletedAt)
  }
}
