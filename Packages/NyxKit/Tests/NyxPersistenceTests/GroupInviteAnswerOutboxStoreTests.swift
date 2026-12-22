import Foundation
import Testing

@testable import NyxPersistence

/// The port of nyx-android's `GroupInviteAnswerOutboxDaoTest`, on a real database: the
/// order the reconnect sweep walks the groups in, the key that keeps one answer per invite of a
/// group, and the counts a remove and a clear report.
@Suite(.timeLimit(.minutes(1)))
struct GroupInviteAnswerOutboxStoreTests {
  private static let groupId = "group-uuid-1"
  private static let otherGroupId = "group-uuid-2"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let outboxStore: GroupInviteAnswerOutboxStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    outboxStore = GroupInviteAnswerOutboxStore(database: database)
  }

  @Test("should list groups by their oldest queued answer first")
  func listsGroupsByTheirOldestAnswer() async throws {
    // Given
    try await outboxStore.enqueue(row(Self.groupId, "nonce-1", queuedAt: 2_000))
    try await outboxStore.enqueue(row(Self.otherGroupId, "nonce-2", queuedAt: 1_000))
    try await outboxStore.enqueue(row(Self.groupId, "nonce-3", queuedAt: 500))

    // Then
    #expect(try await outboxStore.getGroupsWithQueuedAnswer() == [Self.groupId, Self.otherGroupId])
    #expect(
      try await outboxStore.getQueued(groupId: Self.groupId).map(\.nonce) == [
        "nonce-3", "nonce-1",
      ])
  }

  @Test("should keep the first row when the same invite is queued again")
  func keepsTheFirstRow() async throws {
    // Given
    #expect(try await outboxStore.enqueue(row(Self.groupId, "nonce-1", queuedAt: 1_000)) > 0)

    // When
    let again = try await outboxStore.enqueue(row(Self.groupId, "nonce-1", queuedAt: 2_000))

    // Then
    #expect(again == -1)
    #expect(
      try await outboxStore.getQueued(groupId: Self.groupId) == [
        row(Self.groupId, "nonce-1", queuedAt: 1_000)
      ])
  }

  @Test(
    "should tell the same nonce in two groups apart, and remove or clear only what is named")
  func removesOrClearsOnlyWhatIsNamed() async throws {
    // Given
    try await outboxStore.enqueue(row(Self.groupId, "nonce-1", queuedAt: 1_000))
    try await outboxStore.enqueue(row(Self.groupId, "nonce-2", queuedAt: 1_000))
    try await outboxStore.enqueue(row(Self.otherGroupId, "nonce-1", queuedAt: 1_000))

    // Then
    #expect(try await outboxStore.remove(groupId: Self.groupId, nonce: "nonce-1") == 1)
    #expect(try await outboxStore.remove(groupId: Self.groupId, nonce: "nonce-1") == 0)
    #expect(try await outboxStore.getQueued(groupId: Self.groupId).map(\.nonce) == ["nonce-2"])
    #expect(try await outboxStore.clearGroup(groupId: Self.groupId) == 1)
    #expect(try await outboxStore.getGroupsWithQueuedAnswer() == [Self.otherGroupId])
  }

  private func row(_ groupId: String, _ nonce: String, queuedAt: Int64)
    -> GroupInviteAnswerOutboxRecord
  {
    GroupInviteAnswerOutboxRecord(
      groupId: groupId, nonce: nonce, inviterGroupDid: "did:key:zInviterGroupDid000000",
      ourGroupDid: "did:key:zOurGroupDid000000000", ourPairwiseDid: "did:key:zOurPairwise000000000",
      queuedAt: queuedAt)
  }
}
