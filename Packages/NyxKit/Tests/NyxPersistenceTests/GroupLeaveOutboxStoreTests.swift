import Foundation
import Testing

@testable import NyxPersistence

/// The port of nyx-android's `GroupLeaveOutboxDaoTest`, on a real database: the order the
/// reconnect sweep walks the groups in, the IGNORE that keeps the first row of an owed leave, the
/// key that tells two leaves of one group apart by our group DID, and the count a remove reports.
///
/// The test after the port covers `hasQueuedFrom`, which `GroupLeaveOutboxDaoTest` does not.
@Suite(.timeLimit(.minutes(1)))
struct GroupLeaveOutboxStoreTests {
  private static let groupId = "group-uuid-1"
  private static let otherGroupId = "group-uuid-2"
  private static let ourGroupDid = "did:key:zOurGroupDid000000000"
  private static let ourLaterGroupDid = "did:key:zOurGroupDid111111111"
  private static let bobGroupDid = "did:key:zBobGroupDid000000000"
  private static let carolGroupDid = "did:key:zCarolGroupDid00000000"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let outboxStore: GroupLeaveOutboxStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    outboxStore = GroupLeaveOutboxStore(database: database)
  }

  @Test("should list groups by their oldest queued row first")
  func listsGroupsByTheirOldestRow() async throws {
    // Given
    try await outboxStore.enqueue([
      row(Self.groupId, Self.bobGroupDid, queuedAt: 2_000),
      row(Self.otherGroupId, Self.carolGroupDid, queuedAt: 1_000),
    ])

    // When
    let groups = try await outboxStore.getGroupsWithQueuedLeave()

    // Then
    #expect(groups == [Self.otherGroupId, Self.groupId])
  }

  @Test("should keep the first row when the same leave is queued again")
  func keepsTheFirstRow() async throws {
    // Given
    try await outboxStore.enqueue([row(Self.groupId, Self.bobGroupDid, queuedAt: 1_000)])

    // When
    try await outboxStore.enqueue([row(Self.groupId, Self.bobGroupDid, queuedAt: 2_000)])

    // Then
    #expect(
      try await outboxStore.getQueued(groupId: Self.groupId) == [
        row(Self.groupId, Self.bobGroupDid, queuedAt: 1_000)
      ])
  }

  @Test("should keep a leave per group DID of ours, and remove only the one named")
  func keepsALeavePerGroupDidOfOurs() async throws {
    // Given we left the group twice, under two group DIDs, and Bob is owed both leaves
    try await outboxStore.enqueue([
      row(Self.groupId, Self.bobGroupDid, queuedAt: 1_000),
      row(Self.groupId, Self.bobGroupDid, ourGroupDid: Self.ourLaterGroupDid, queuedAt: 3_000),
    ])

    // When the first goes out
    let removed = try await outboxStore.remove(
      groupId: Self.groupId, ourGroupDid: Self.ourGroupDid, recipientDid: Self.bobGroupDid)

    // Then only the later one is left
    #expect(removed == 1)
    #expect(
      try await outboxStore.getQueued(groupId: Self.groupId).map(\.ourGroupDid) == [
        Self.ourLaterGroupDid
      ])
    #expect(
      try await outboxStore.remove(
        groupId: Self.groupId, ourGroupDid: Self.ourGroupDid, recipientDid: Self.bobGroupDid) == 0)
  }

  @Test("hasQueuedFrom says whether any group still owes a leave from that DID")
  func hasQueuedFrom() async throws {
    try await outboxStore.enqueue([
      row(Self.groupId, Self.bobGroupDid, queuedAt: 1_000),
      row(Self.groupId, Self.carolGroupDid, queuedAt: 1_000),
    ])

    #expect(try await outboxStore.hasQueuedFrom(ourGroupDid: Self.ourGroupDid))
    #expect(!(try await outboxStore.hasQueuedFrom(ourGroupDid: Self.ourLaterGroupDid)))

    try await outboxStore.remove(
      groupId: Self.groupId, ourGroupDid: Self.ourGroupDid, recipientDid: Self.bobGroupDid)
    #expect(try await outboxStore.hasQueuedFrom(ourGroupDid: Self.ourGroupDid))
    try await outboxStore.remove(
      groupId: Self.groupId, ourGroupDid: Self.ourGroupDid, recipientDid: Self.carolGroupDid)
    #expect(!(try await outboxStore.hasQueuedFrom(ourGroupDid: Self.ourGroupDid)))
  }

  private func row(
    _ groupId: String,
    _ recipientDid: String,
    ourGroupDid: String = ourGroupDid,
    queuedAt: Int64
  ) -> GroupLeaveOutboxRecord {
    GroupLeaveOutboxRecord(
      groupId: groupId, recipientDid: recipientDid, ourGroupDid: ourGroupDid, queuedAt: queuedAt)
  }
}
