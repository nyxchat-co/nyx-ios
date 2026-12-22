import Foundation
import Testing

@testable import NyxPersistence

/// The port of nyx-android's `GroupPendingRemovalDaoTest`, on a real database: the order
/// the kept removals come back in, the unique key that keeps one row per removal, and the trims
/// that keep only the newest rows of one sender, or of the senders that are not current members.
///
/// The tests after the port cover the key a row gets, which `GroupPendingRemovalDaoTest` does not,
/// and a negative `keep`.
@Suite(.timeLimit(.minutes(1)))
struct GroupPendingRemovalStoreTests {
  private static let groupId = "group-uuid-1"
  private static let otherGroupId = "group-uuid-2"
  private static let bobGroupDid = "did:key:zBobGroupDid000000000"
  private static let carolGroupDid = "did:key:zCarolGroupDid00000000"
  private static let ourGroupDid = "did:key:zOurGroupDid000000000"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let store: GroupPendingRemovalStore
  private let memberStore: GroupMemberStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    store = GroupPendingRemovalStore(database: database)
    memberStore = GroupMemberStore(database: database)
  }

  @Test("should keep one row per removal, in the order the removals arrived")
  func keepsOneRowPerRemoval() async throws {
    // Given
    try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:zFirst"))
    try await store.insert(row(Self.groupId, Self.carolGroupDid, "did:key:zFirst"))

    // When the first removal arrives again
    let again = try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:zFirst"))

    // Then it keeps its place
    #expect(again == -1)
    let kept = try await store.getForGroup(groupId: Self.groupId)
    #expect(kept.map(\.senderDid) == [Self.bobGroupDid, Self.carolGroupDid])
    #expect(kept.map(\.removedDid) == ["did:key:zFirst", "did:key:zFirst"])
  }

  @Test("should trim one sender to its newest rows and leave other senders and groups alone")
  func trimsOneSender() async throws {
    // Given
    for index in 1...5 {
      try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:z\(index)"))
    }
    try await store.insert(row(Self.groupId, Self.carolGroupDid, "did:key:zCarols"))
    try await store.insert(row(Self.otherGroupId, Self.bobGroupDid, "did:key:zOther"))

    // When
    let dropped = try await store.trimSender(
      groupId: Self.groupId, senderDid: Self.bobGroupDid, keep: 3)

    // Then
    #expect(dropped == 2)
    #expect(
      try await store.getForGroup(groupId: Self.groupId).map(\.removedDid) == [
        "did:key:z3", "did:key:z4", "did:key:z5", "did:key:zCarols",
      ])
    #expect(
      try await store.trimSender(groupId: Self.groupId, senderDid: Self.bobGroupDid, keep: 3) == 0)
    #expect(try await store.getForGroup(groupId: Self.otherGroupId).count == 1)
  }

  @Test(
    "should trim the senders that are not current members together, and never touch a current member's rows"
  )
  func trimsTheNonMemberSenders() async throws {
    // Given Bob is a current member of the group, Carol left it, we hold our own row, and
    // Mallory's DIDs have no row at all; Bob's rows are the oldest
    try await memberStore.insertMember(member(Self.bobGroupDid))
    try await memberStore.insertMember(member(Self.carolGroupDid, leftAt: 2_000))
    try await memberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    // In another group the minted DIDs are members, which says nothing about this one
    try await memberStore.insertMember(member("did:key:zMinted1", groupId: Self.otherGroupId))
    try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:zBobs1"))
    try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:zBobs2"))
    try await store.insert(row(Self.groupId, Self.carolGroupDid, "did:key:zCarols"))
    try await store.insert(row(Self.groupId, Self.ourGroupDid, "did:key:zOurs"))
    for index in 1...3 {
      try await store.insert(
        row(Self.groupId, "did:key:zMinted\(index)", "did:key:zRandom\(index)"))
    }
    try await store.insert(row(Self.otherGroupId, "did:key:zMinted9", "did:key:zOther"))

    // When
    let dropped = try await store.trimNonMemberSenders(groupId: Self.groupId, keep: 2)

    // Then the oldest rows of everybody but Bob went, and Bob's stayed
    #expect(dropped == 3)
    #expect(
      try await store.getForGroup(groupId: Self.groupId).map(\.removedDid) == [
        "did:key:zBobs1", "did:key:zBobs2", "did:key:zRandom2", "did:key:zRandom3",
      ])
    #expect(try await store.trimNonMemberSenders(groupId: Self.groupId, keep: 2) == 0)
    #expect(try await store.getForGroup(groupId: Self.otherGroupId).count == 1)
  }

  @Test("should clear only the group named")
  func clearsOnlyTheGroupNamed() async throws {
    // Given
    try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:z1"))
    try await store.insert(row(Self.otherGroupId, Self.bobGroupDid, "did:key:z1"))

    // Then
    #expect(try await store.clearGroup(groupId: Self.groupId) == 1)
    #expect(try await store.getForGroup(groupId: Self.groupId) == [])
    #expect(try await store.getForGroup(groupId: Self.otherGroupId).count == 1)
  }

  // MARK: - The key and the bound GroupPendingRemovalDaoTest does not cover

  @Test("a row with id 0 gets the next key, which insert returns; another id is kept")
  func rowKeys() async throws {
    let first = try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:z1"))
    let second = try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:z2"))
    var explicit = row(Self.groupId, Self.bobGroupDid, "did:key:z3")
    explicit.id = 40
    let third = try await store.insert(explicit)
    let fourth = try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:z4"))

    #expect([first, second, third, fourth] == [1, 2, 40, 41])
    #expect(try await store.getForGroup(groupId: Self.groupId).map(\.id) == [1, 2, 40, 41])
  }

  @Test("a negative keep drops nothing, as SQLite reads a negative LIMIT as none")
  func negativeKeep() async throws {
    try await store.insert(row(Self.groupId, Self.bobGroupDid, "did:key:z1"))
    try await store.insert(row(Self.groupId, "did:key:zMinted1", "did:key:z2"))

    #expect(
      try await store.trimSender(groupId: Self.groupId, senderDid: Self.bobGroupDid, keep: -1) == 0)
    #expect(try await store.trimNonMemberSenders(groupId: Self.groupId, keep: -1) == 0)
    #expect(try await store.trimNonMemberSenders(groupId: Self.groupId, keep: 0) == 2)
  }

  private func row(_ groupId: String, _ sender: String, _ removed: String)
    -> GroupPendingRemovalRecord
  {
    GroupPendingRemovalRecord(
      groupId: groupId, senderDid: sender, removedDid: removed, receivedAt: 1_000)
  }

  private func member(
    _ did: String, groupId: String = groupId, isSelf: Bool = false, leftAt: Int64? = nil
  ) -> GroupMemberRecord {
    GroupMemberRecord(
      groupId: groupId, groupDid: did, displayName: "", isSelf: isSelf, addedAt: 1_000,
      leftAt: leftAt, leftReason: leftAt.map { _ in "LEFT" })
  }
}
