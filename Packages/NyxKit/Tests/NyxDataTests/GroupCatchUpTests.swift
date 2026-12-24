import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// `GroupCatchUp` over real stores: nyx-android's `GroupCatchUpTest`.
@Suite(.timeLimit(.minutes(1)))
struct GroupCatchUpTests {
  private static let group = "group-1"
  private static let ours = "did:key:zOurs"
  private static let back = "did:key:zBack"
  private static let joined = "did:key:zJoined"
  private static let removed = "did:key:zRemoved"
  private static let left = "did:key:zLeft"
  private static let day: Int64 = 24 * 60 * 60 * 1_000
  private static let now: Int64 = 1_800_000_000_000
  private static let longAgo = now - 300 * day
  private static let lastHeard = now - 40 * day

  private let storage: TestDatabase
  private let preferences = InMemoryAutoDownloadPreferences()
  private let clock = ManualClock(wallMillis: now)

  init() throws { storage = try TestDatabase() }

  private var rosterOutbox: GroupRosterOutboxStore {
    GroupRosterOutboxStore(database: storage.database)
  }
  private var removeOutbox: GroupRemoveOutboxStore {
    GroupRemoveOutboxStore(database: storage.database)
  }

  private func catchUp(draw: Double = 0, restoredAt: Int64? = nil) -> GroupCatchUp {
    GroupCatchUp(
      members: storage.groupMembers, rosterOutbox: rosterOutbox, removeOutbox: removeOutbox,
      preferences: preferences, history: FixedRestoredHistory(restoredAt), clock: clock,
      draw: { draw })
  }

  private func member(
    _ did: String, addedAt: Int64 = longAgo, leftAt: Int64? = nil, reason: String? = nil,
    creator: String? = nil
  ) async throws {
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.group, groupDid: did, displayName: "Name", isSelf: did == Self.ours,
        addedAt: addedAt, leftAt: leftAt, leftReason: reason, adminDid: creator))
  }

  /// A group in which, while `back` was away, one member joined, one was removed and one left.
  private func givenGroup(creator: String, ourAddedAt: Int64 = longAgo) async throws {
    try await member(Self.ours, addedAt: ourAddedAt, creator: creator)
    try await member(Self.back)
    try await member(Self.joined, addedAt: Self.now - 20 * Self.day)
    try await member(Self.removed, leftAt: Self.now - 15 * Self.day, reason: "REMOVED")
    try await member(Self.left, leftAt: Self.now - 10 * Self.day, reason: "LEFT")
    try await member("did:key:zLongGone", leftAt: Self.now - 200 * Self.day, reason: "REMOVED")
  }

  private func heard(
    _ catchUp: GroupCatchUp, ourDid: String = ours, from member: String = back
  ) async throws {
    try await catchUp.heard(ourDid: ourDid, memberDid: member, previousAt: Self.lastHeard)
  }

  private func rosters() async throws -> [String] {
    try await rosterOutbox.getAllQueued().map(\.recipientDid)
  }

  @Test("the creator owes a member who is back the roster and what it missed, soon")
  func creatorAnswers() async throws {
    try await givenGroup(creator: Self.ours)

    try await heard(catchUp(draw: 0.5))

    let removals = try await removeOutbox.getAllQueued()
    #expect(try await rosters() == [Self.back])
    #expect(Set(removals.map(\.removedDid)) == [Self.removed, Self.left])
    #expect(removals.allSatisfy { $0.recipientDid == Self.back && $0.ourGroupDid == Self.ours })
    var due = try await catchUp().due().makeAsyncIterator()
    #expect(await due.next() == Self.now + 105_000)
  }

  @Test("about ten members of a large group answer, with the roster alone")
  func fewMembersAnswer() async throws {
    try await givenGroup(creator: Self.back, ourAddedAt: Self.now - 5 * Self.day)
    for index in 0..<38 { try await member("did:key:zOther\(index)") }

    // 39 other members who are not the one that is back: ten of them is a chance of 0.256
    try await heard(catchUp(draw: 0.26))
    #expect(try await rosters().isEmpty)

    try await heard(catchUp(draw: 0.25))
    #expect(try await rosters() == [Self.back])
    #expect(try await removeOutbox.getAllQueued().isEmpty)
  }

  @Test("nothing is owed to a removed member, to a stranger, or when nobody joined or left")
  func nothingOwed() async throws {
    try await givenGroup(creator: Self.ours)
    try await heard(catchUp(), from: Self.removed)
    try await heard(catchUp(), from: "did:key:zStranger")
    try await heard(catchUp(), ourDid: "did:key:zContactChat")

    for did in [Self.joined, Self.removed, Self.left] {
      try await storage.groupMembers.deleteMemberByDid(groupId: Self.group, groupDid: did)
    }
    try await heard(catchUp())

    #expect(try await rosters().isEmpty)
    #expect(try await removeOutbox.getAllQueued().isEmpty)
  }

  @Test("a member that may itself have missed a removal gives out no roster")
  func incompleteMemberIsSilent() async throws {
    try await givenGroup(creator: Self.back, ourAddedAt: Self.now - 100 * Self.day)

    // An absence before this version, which kept no note of it, could have hidden the removal
    try await heard(catchUp())

    #expect(try await rosters().isEmpty)
  }

  @Test("the creator gives out nothing after a restore, or for a silence that was its own absence")
  func creatorThatWasAway() async throws {
    try await givenGroup(creator: Self.ours)
    try await heard(catchUp(restoredAt: Self.now - 60 * Self.day))
    #expect(try await rosters().isEmpty)

    clock.advance(by: .seconds(30 * 24 * 60 * 60))
    try await heard(catchUp())
    #expect(try await rosters().isEmpty)
  }
}
