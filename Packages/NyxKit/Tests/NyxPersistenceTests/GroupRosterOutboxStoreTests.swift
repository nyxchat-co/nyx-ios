import Foundation
import Testing

@testable import NyxPersistence

/// The port of nyx-android's `GroupRosterOutboxDaoTest`, on a real database.
///
/// The repository tests drive the roster outbox through an in-memory fake, so this is the one test
/// that exercises the queries themselves: the order the reconnect sweep walks the groups in, the
/// REPLACE that keeps one row per owed recipient, and the counts the deletes report.
@Suite(.timeLimit(.minutes(1)))
struct GroupRosterOutboxStoreTests {
  private static let groupId = "group-uuid-1"
  private static let otherGroupId = "group-uuid-2"
  private static let bobGroupDid = "did:key:zBobGroupDid000000000"
  private static let carolGroupDid = "did:key:zCarolGroupDid00000000"
  private static let daveGroupDid = "did:key:zDaveGroupDid000000000"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let outboxStore: GroupRosterOutboxStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    outboxStore = GroupRosterOutboxStore(database: database)
  }

  @Test("should list groups by their oldest queued row first")
  func listsGroupsByTheirOldestRow() async throws {
    // Given the second group queued later overall but holds the single oldest row
    try await outboxStore.enqueue([
      row(Self.groupId, Self.bobGroupDid, queuedAt: 2_000),
      row(Self.groupId, Self.carolGroupDid, queuedAt: 5_000),
      row(Self.otherGroupId, Self.daveGroupDid, queuedAt: 1_000),
    ])

    // When
    let groups = try await outboxStore.getGroupsWithQueuedRoster()

    // Then each group is listed once, the longest-waiting obligation leading
    #expect(groups == [Self.otherGroupId, Self.groupId])
  }

  @Test("should keep one row and refresh its age when a recipient is queued again")
  func keepsOneRowAndRefreshesItsAge() async throws {
    // Given Bob has waited the longest
    try await outboxStore.enqueue([row(Self.groupId, Self.bobGroupDid, queuedAt: 1_000)])
    try await outboxStore.enqueue([row(Self.otherGroupId, Self.daveGroupDid, queuedAt: 2_000)])

    // When a later accept queues Bob again
    try await outboxStore.enqueue([row(Self.groupId, Self.bobGroupDid, queuedAt: 3_000)])

    // Then Bob is owed one roster, not two, and his group now counts as the newer queue
    #expect(try await outboxStore.getQueuedRecipients(groupId: Self.groupId) == [Self.bobGroupDid])
    #expect(try await outboxStore.getGroupsWithQueuedRoster() == [Self.otherGroupId, Self.groupId])
  }

  @Test("should list only the recipients queued for the asked group")
  func listsOnlyTheAskedGroupsRecipients() async throws {
    // Given
    try await outboxStore.enqueue([
      row(Self.groupId, Self.bobGroupDid),
      row(Self.groupId, Self.carolGroupDid),
      row(Self.otherGroupId, Self.daveGroupDid),
    ])

    // When
    let recipients = try await outboxStore.getQueuedRecipients(groupId: Self.groupId)

    // Then
    #expect(Set(recipients) == [Self.bobGroupDid, Self.carolGroupDid])
  }

  @Test("should remove one recipient and report how many rows went")
  func removesOneRecipient() async throws {
    // Given
    try await outboxStore.enqueue([
      row(Self.groupId, Self.bobGroupDid), row(Self.groupId, Self.carolGroupDid),
    ])

    // When
    let removed = try await outboxStore.remove(
      groupId: Self.groupId, recipientDid: Self.bobGroupDid)
    let removedAgain = try await outboxStore.remove(
      groupId: Self.groupId, recipientDid: Self.bobGroupDid)

    // Then only Bob left the queue, and a second remove is a no-op
    #expect(removed == 1)
    #expect(removedAgain == 0)
    #expect(
      try await outboxStore.getQueuedRecipients(groupId: Self.groupId) == [Self.carolGroupDid])
  }

  @Test("should clear one group's queue and leave the other groups queued")
  func clearsOneGroupsQueue() async throws {
    // Given
    try await outboxStore.enqueue([
      row(Self.groupId, Self.bobGroupDid),
      row(Self.groupId, Self.carolGroupDid),
      row(Self.otherGroupId, Self.daveGroupDid),
    ])

    // When
    let cleared = try await outboxStore.clearGroup(groupId: Self.groupId)

    // Then
    #expect(cleared == 2)
    #expect(try await outboxStore.getQueuedRecipients(groupId: Self.groupId) == [])
    #expect(try await outboxStore.getGroupsWithQueuedRoster() == [Self.otherGroupId])
  }

  private func row(_ groupId: String, _ recipientDid: String, queuedAt: Int64 = 1_000)
    -> GroupRosterOutboxRecord
  {
    GroupRosterOutboxRecord(groupId: groupId, recipientDid: recipientDid, queuedAt: queuedAt)
  }
}
