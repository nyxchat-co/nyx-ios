import Foundation
import GRDB
import NyxTestSupport
import Testing
import os

@testable import NyxPersistence

/// The port of nyx-android's `GroupMemberDaoTest`, on a real database: the SQL behind the
/// member lookups and the member insert.
///
/// `insertMember(_:)` never replaces a row: a roster or an accept that names a DID we already hold
/// in a group must leave that row (our own self row above all) exactly as it is.
///
/// Inbound routing reads `findAllRowsByGroupDid(_:)`: the chat handler files a group message under
/// the group it names, and the delivered-receipt handler lets a group DID confirm our messages
/// only when it resolves. `GroupRepository.findGroupIdByMemberDid` fails closed on what this
/// returns, so it has to return every row, our own included. `isGroupDidUsedOutside` is how the
/// repository keeps a group DID in one group when it writes a member.
///
/// `getAllOurGroupDids()` feeds the re-advertise after every reconnect: it has to return our own
/// DID in each group and only ours: another member's DID is theirs to advertise, and this device
/// holds no key to sign an AUTH for it.
///
/// A member who left keeps their row with `left_at` set, as a tombstone
/// (`docs/protocols/groups.md`, "Leaving and removal"): the routing, sending and member-list reads
/// skip it, the DID-occupancy checks and `getMember` still see it, and nothing but `markLeft`
/// writes it.
///
/// The tests after the port cover the methods `GroupMemberDaoTest` does not, the streams'
/// observation, and a write inside a `GRDBTransactionRunner` transaction.
@Suite(.timeLimit(.minutes(1)))
struct GroupMemberStoreTests {
  private static let groupId = "group-uuid-1"
  private static let otherGroupId = "group-uuid-2"
  private static let ourGroupDid = "did:key:zOurGroupDid000000000"
  private static let bobGroupDid = "did:key:zBobGroupDid000000000"
  private static let ourSecondGroupDid = "did:key:zOurGroupDid111111111"
  private static let carolGroupDid = "did:key:zCarolGroupDid00000000"
  private static let strangerDid = "did:key:zStranger00000000000"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let groupMemberStore: GroupMemberStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    groupMemberStore = GroupMemberStore(database: database)
  }

  @Test("insertMember_keepsTheExistingRowWhenTheGroupAlreadyHasTheDid")
  func insertMemberKeepsTheExistingRow() async throws {
    // Given Bob's row as we first learned it
    let first = try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, name: "Bobo", addedAt: 1_000))

    // When a later write names the same DID in the same group with another name and join time
    let second = try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, name: "Mallory", addedAt: 2_000))

    // Then the write is ignored rather than replacing the row
    #expect(first > 0)
    #expect(second == -1)
    let stored = try await groupMemberStore.getMember(
      groupId: Self.groupId, groupDid: Self.bobGroupDid)
    #expect(stored?.displayName == "Bobo")
    #expect(stored?.addedAt == 1_000)
    #expect(try await groupMemberStore.getMemberCount(groupId: Self.groupId) == 1)
  }

  @Test("firstDids_followsAMemberMovedTwiceBackToTheirFirstDid")
  func firstDidsFollowsTheMoveChain() async throws {
    // Given Bob, who moved from his first DID to a second and then to a third
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false, name: "Bob"))
    try await groupMemberStore.moveDid(
      groupId: Self.groupId, from: Self.bobGroupDid, to: Self.carolGroupDid, at: 1_000)
    try await groupMemberStore.moveDid(
      groupId: Self.groupId, from: Self.carolGroupDid, to: Self.strangerDid, at: 2_000)

    // When the first DIDs are read for the list
    let first = try await groupMemberStore.firstDids(groupId: Self.groupId)

    // Then every later DID leads back to the first, so the avatar colour never changes,
    // and a DID that never moved is not in the map
    #expect(first[Self.strangerDid] == Self.bobGroupDid)
    #expect(first[Self.carolGroupDid] == Self.bobGroupDid)
    #expect(first[Self.bobGroupDid] == nil)
  }

  @Test("insertMember_neverTurnsOurOwnRowIntoAnotherMembers")
  func insertMemberNeverTurnsOurOwnRowIntoAnotherMembers() async throws {
    // Given our own membership row
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))

    // When a write names our group DID as somebody else in the same group
    let result = try await groupMemberStore.insertMember(
      member(Self.ourGroupDid, isSelf: false, name: "Mallory", addedAt: 2_000))

    // Then our row still says it is ours
    #expect(result == -1)
    #expect(try await groupMemberStore.getOurGroupDid(groupId: Self.groupId) == Self.ourGroupDid)
    #expect(try await groupMemberStore.getSelfMember(groupId: Self.groupId)?.displayName == "Alice")
  }

  @Test("isGroupDidUsedOutside_seesOurSelfRowInAnotherGroup")
  func isGroupDidUsedOutsideSeesOurSelfRowInAnotherGroup() async throws {
    // Given our self row in the other group
    try await groupMemberStore.insertMember(
      member(Self.ourSecondGroupDid, isSelf: true, groupId: Self.otherGroupId))

    // When / Then
    #expect(
      try await groupMemberStore.isGroupDidUsedOutside(
        groupDid: Self.ourSecondGroupDid, groupId: Self.groupId))
  }

  @Test("isGroupDidUsedOutside_seesAnotherMembersRowInAnotherGroup")
  func isGroupDidUsedOutsideSeesAnotherMembersRowInAnotherGroup() async throws {
    // Given Carol is a member of the other group
    try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, groupId: Self.otherGroupId))

    // When / Then
    #expect(
      try await groupMemberStore.isGroupDidUsedOutside(
        groupDid: Self.carolGroupDid, groupId: Self.groupId))
  }

  @Test("isGroupDidUsedOutside_ignoresRowsInTheSameGroup")
  func isGroupDidUsedOutsideIgnoresRowsInTheSameGroup() async throws {
    // Given the DID is known only in this group, as our row and as another member's
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))

    // When / Then neither counts as "used outside"
    #expect(
      !(try await groupMemberStore.isGroupDidUsedOutside(
        groupDid: Self.ourGroupDid, groupId: Self.groupId)))
    #expect(
      !(try await groupMemberStore.isGroupDidUsedOutside(
        groupDid: Self.bobGroupDid, groupId: Self.groupId)))
    #expect(
      !(try await groupMemberStore.isGroupDidUsedOutside(
        groupDid: Self.strangerDid, groupId: Self.groupId)))
  }

  @Test("getGroupDidsOutside_returnsEveryOtherGroupsDidOnceOurSelfRowsIncluded")
  func getGroupDidsOutsideReturnsEveryOtherGroupsDidOnce() async throws {
    // Given our self row and Bob's row in this group; our self row and Carol in another group;
    // and Bob's DID again in both of the other groups
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))
    try await groupMemberStore.insertMember(
      member(Self.ourSecondGroupDid, isSelf: true, groupId: Self.otherGroupId))
    try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, groupId: Self.otherGroupId))
    try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, groupId: Self.otherGroupId))
    try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, groupId: "group-uuid-3"))

    // When
    let outside = try await groupMemberStore.getGroupDidsOutside(groupId: Self.groupId)

    // Then every DID the other groups hold, each once, and nothing only this group holds
    #expect(outside.sorted() == [Self.bobGroupDid, Self.carolGroupDid, Self.ourSecondGroupDid])
  }

  @Test("findAllRowsByGroupDid_returnsEveryRowCarryingTheDid")
  func findAllRowsByGroupDidReturnsEveryRowCarryingTheDid() async throws {
    // Given the same DID as our self row in one group and as a member row in another, next to an
    // unrelated member
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(
      member(Self.ourGroupDid, isSelf: false, groupId: Self.otherGroupId))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))

    // When
    let rows = try await groupMemberStore.findAllRowsByGroupDid(Self.ourGroupDid)

    // Then both rows come back, the self row included, and nothing else
    #expect(
      Set(rows.map { GroupAndSelf(groupId: $0.groupId, isSelf: $0.isSelf) }) == [
        GroupAndSelf(groupId: Self.groupId, isSelf: true),
        GroupAndSelf(groupId: Self.otherGroupId, isSelf: false),
      ])
    #expect(rows.count == 2)
    #expect(try await groupMemberStore.findAllRowsByGroupDid(Self.strangerDid) == [])
  }

  @Test("findMemberByGroupDid_resolvesAnotherMembersGroupDid")
  func findMemberByGroupDidResolvesAnotherMembersGroupDid() async throws {
    // Given
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))

    // When
    let found = try await groupMemberStore.findMemberByGroupDid(Self.bobGroupDid)

    // Then
    #expect(found?.groupId == Self.groupId)
    #expect(found?.groupDid == Self.bobGroupDid)
  }

  @Test("findMemberByGroupDid_neverResolvesOurOwnGroupDid")
  func findMemberByGroupDidNeverResolvesOurOwnGroupDid() async throws {
    // Given our own membership row is the only row carrying this DID
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))

    // When a frame claims to come from our own group DID
    let found = try await groupMemberStore.findMemberByGroupDid(Self.ourGroupDid)

    // Then it resolves to nothing: we never file our own DID as inbound or let it confirm our own
    // messages
    #expect(found == nil)
  }

  @Test("findMemberByGroupDid_skipsOurRowEvenWhenAnotherGroupListsTheSameDid")
  func findMemberByGroupDidSkipsOurRow() async throws {
    // Given a peer's roster that (wrongly or maliciously) names our group DID as a member of a
    // second group, next to our own self row in the first
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(
      member(Self.ourGroupDid, isSelf: false, groupId: Self.otherGroupId))

    // When
    let found = try await groupMemberStore.findMemberByGroupDid(Self.ourGroupDid)

    // Then only the non-self row can match; our own row is never the answer
    #expect(found?.groupId == Self.otherGroupId)
  }

  @Test("findMemberByGroupDid_resolvesNothingForAnUnknownDid")
  func findMemberByGroupDidResolvesNothingForAnUnknownDid() async throws {
    // Given
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))

    // When
    let found = try await groupMemberStore.findMemberByGroupDid(Self.strangerDid)

    // Then
    #expect(found == nil)
  }

  @Test("getAllOurGroupDids_returnsOurDidInEveryGroupAndNoOtherMember")
  func getAllOurGroupDidsReturnsOurDidInEveryGroup() async throws {
    // Given our self row in two groups, next to other members in both
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))
    try await groupMemberStore.insertMember(
      member(Self.ourSecondGroupDid, isSelf: true, groupId: Self.otherGroupId))
    try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, groupId: Self.otherGroupId))

    // When
    let ours = try await groupMemberStore.getAllOurGroupDids()

    // Then exactly the DIDs the mediator routes group traffic to us on, one per group
    #expect(Set(ours) == [Self.ourGroupDid, Self.ourSecondGroupDid])
    #expect(ours.count == 2)
  }

  @Test("getAllOurGroupDids_returnsNothingWhenWeAreInNoGroup")
  func getAllOurGroupDidsReturnsNothingWhenWeAreInNoGroup() async throws {
    // Given only another member's row
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))

    // When / Then
    #expect(try await groupMemberStore.getAllOurGroupDids() == [])
  }

  // MARK: - Tombstones (group-leave)

  @Test("markLeft_setsWhenAndWhyOnceAndKeepsTheRow")
  func markLeftSetsWhenAndWhyOnce() async throws {
    // Given Carol is a member
    try await groupMemberStore.insertMember(member(Self.carolGroupDid, isSelf: false, name: "Caty"))

    // When she leaves, and a second leave for her follows later
    let first = try await groupMemberStore.markLeft(
      groupId: Self.groupId, groupDid: Self.carolGroupDid, leftAt: 5_000, reason: "LEFT")
    let second = try await groupMemberStore.markLeft(
      groupId: Self.groupId, groupDid: Self.carolGroupDid, leftAt: 9_000, reason: "REMOVED")

    // Then the first one stands, and the row keeps her name and join time
    #expect(first == 1)
    #expect(second == 0)
    let row = try await groupMemberStore.getMember(
      groupId: Self.groupId, groupDid: Self.carolGroupDid)
    #expect(row?.leftAt == 5_000)
    #expect(row?.leftReason == "LEFT")
    #expect(row?.displayName == "Caty")
    #expect(row?.addedAt == 1_000)
  }

  @Test("markLeft_neverTouchesOurOwnRow")
  func markLeftNeverTouchesOurOwnRow() async throws {
    // Given our own row
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))

    // When a leave names our DID
    let changed = try await groupMemberStore.markLeft(
      groupId: Self.groupId, groupDid: Self.ourGroupDid, leftAt: 5_000, reason: "LEFT")

    // Then
    #expect(changed == 0)
    #expect(try await groupMemberStore.getSelfMember(groupId: Self.groupId)?.leftAt == nil)
  }

  @Test("routingAndSendingReads_skipAMemberWhoLeft")
  func routingAndSendingReadsSkipAMemberWhoLeft() async throws {
    // Given us, Bob and Carol, and Carol has left
    try await givenCarolLeftAGroupWithUsAndBob()

    // Then sending and routing see only Bob
    #expect(
      try await groupMemberStore.getOtherMemberDids(groupId: Self.groupId) == [Self.bobGroupDid])
    #expect(
      !(try await groupMemberStore.isMember(groupId: Self.groupId, groupDid: Self.carolGroupDid)))
    #expect(try await groupMemberStore.isMember(groupId: Self.groupId, groupDid: Self.bobGroupDid))
    #expect(try await groupMemberStore.findAllRowsByGroupDid(Self.carolGroupDid) == [])
    #expect(try await groupMemberStore.getMemberCount(groupId: Self.groupId) == 2)
  }

  @Test("memberList_skipsAMemberWhoLeftAndTheSenderListKeepsThem")
  func memberListSkipsAMemberWhoLeftAndTheSenderListKeepsThem() async throws {
    // Given us, Bob and Carol, and Carol has left
    try await givenCarolLeftAGroupWithUsAndBob()

    // Then the member list and the roster snapshot name us and Bob
    let members = try await first(groupMemberStore.getMembersForGroup(groupId: Self.groupId))
    #expect(members?.map(\.groupDid) == [Self.ourGroupDid, Self.bobGroupDid])
    #expect(
      try await groupMemberStore.getMembersForGroupSnapshot(groupId: Self.groupId).map(\.groupDid)
        == [Self.ourGroupDid, Self.bobGroupDid])

    // And the senders still name Carol, so her old messages keep her name
    let senders = try #require(
      try await first(groupMemberStore.getMembersIncludingLeft(groupId: Self.groupId)))
    #expect(senders.map(\.groupDid) == [Self.ourGroupDid, Self.bobGroupDid, Self.carolGroupDid])
    #expect(senders.filter { $0.groupDid == Self.carolGroupDid }.map(\.displayName) == ["Caty"])
  }

  @Test("getLeftMembers_returnsOnlyTheRowsOfMembersWhoLeftInEveryGroup")
  func getLeftMembersReturnsOnlyTheRowsOfMembersWhoLeft() async throws {
    // Given us, Bob and Carol, and Carol has left; and our own row in another group
    try await givenCarolLeftAGroupWithUsAndBob()
    try await groupMemberStore.insertMember(
      member(Self.ourSecondGroupDid, isSelf: true, groupId: Self.otherGroupId, addedAt: 4_000))

    // Then only Carol's tombstone is returned, under the name her old messages carry
    let left = try #require(try await first(groupMemberStore.getLeftMembers()))
    #expect(
      left.map { GroupAndDid(groupId: $0.groupId, groupDid: $0.groupDid) } == [
        GroupAndDid(groupId: Self.groupId, groupDid: Self.carolGroupDid)
      ])
    #expect(left.map(\.displayName) == ["Caty"])
  }

  @Test("occupancyChecks_stillCountAMemberWhoLeft")
  func occupancyChecksStillCountAMemberWhoLeft() async throws {
    // Given us, Bob and Carol, and Carol has left
    try await givenCarolLeftAGroupWithUsAndBob()

    // Then her DID stays spoken for everywhere on the device
    #expect(try await groupMemberStore.findMemberByGroupDid(Self.carolGroupDid) != nil)
    #expect(
      try await groupMemberStore.isGroupDidUsedOutside(
        groupDid: Self.carolGroupDid, groupId: Self.otherGroupId))
    #expect(
      try await groupMemberStore.getGroupDidsOutside(groupId: Self.otherGroupId).contains(
        Self.carolGroupDid))
    #expect(
      try await groupMemberStore.getMember(groupId: Self.groupId, groupDid: Self.carolGroupDid)
        != nil)
  }

  @Test("insertMember_neverClearsATombstone")
  func insertMemberNeverClearsATombstone() async throws {
    // Given Carol has left
    try await givenCarolLeftAGroupWithUsAndBob()

    // When a write names her again
    let rowId = try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, name: "Carol again", addedAt: 7_000))

    // Then IGNORE keeps the tombstone as it was
    #expect(rowId == -1)
    let row = try await groupMemberStore.getMember(
      groupId: Self.groupId, groupDid: Self.carolGroupDid)
    #expect(row?.leftAt == 5_000)
    #expect(row?.displayName == "Caty")
  }

  @Test("deleteCurrentMembersForGroup_keepsTheTombstones")
  func deleteCurrentMembersForGroupKeepsTheTombstones() async throws {
    // Given us, Bob and Carol, and Carol has left
    try await givenCarolLeftAGroupWithUsAndBob()

    // When we leave
    try await groupMemberStore.deleteCurrentMembersForGroup(groupId: Self.groupId)

    // Then our row and Bob's are gone, and Carol's tombstone still names her and holds her DID
    #expect(try await groupMemberStore.getSelfMember(groupId: Self.groupId) == nil)
    #expect(
      try await groupMemberStore.getMember(groupId: Self.groupId, groupDid: Self.bobGroupDid)
        == nil)
    #expect(
      try await first(groupMemberStore.getMembersIncludingLeft(groupId: Self.groupId))?.map(
        \.displayName) == ["Caty"])
    #expect(
      try await groupMemberStore.isGroupDidUsedOutside(
        groupDid: Self.carolGroupDid, groupId: Self.otherGroupId))
  }

  // MARK: - The methods GroupMemberDaoTest does not cover

  @Test("the new row id counts up from 1, one per row inserted")
  func insertMemberReturnsTheRowId() async throws {
    let first = try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    let second = try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))

    #expect(first == 1)
    #expect(second == 2)
  }

  @Test("deleteMember and deleteMemberByDid delete the row of that group and DID only")
  func deletesByKey() async throws {
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))
    try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, groupId: Self.otherGroupId))
    try await groupMemberStore.insertMember(member(Self.carolGroupDid, isSelf: false))

    // The row with the key of the one given, whatever its other columns hold
    try await groupMemberStore.deleteMember(
      member(Self.bobGroupDid, isSelf: true, name: "Other", addedAt: 9_000))
    try await groupMemberStore.deleteMemberByDid(
      groupId: Self.otherGroupId, groupDid: Self.carolGroupDid)

    #expect(
      try await groupMemberStore.getAllRowsForGroup(groupId: Self.groupId).map(\.groupDid) == [
        Self.carolGroupDid
      ])
    #expect(
      try await groupMemberStore.getAllRowsForGroup(groupId: Self.otherGroupId).map(\.groupDid)
        == [Self.bobGroupDid])

    try await groupMemberStore.deleteMemberByDid(
      groupId: Self.groupId, groupDid: Self.carolGroupDid)
    #expect(try await groupMemberStore.getAllRowsForGroup(groupId: Self.groupId) == [])
  }

  @Test("deleteAllMembersForGroup deletes the tombstones too, and only of that group")
  func deleteAllMembersForGroup() async throws {
    try await givenCarolLeftAGroupWithUsAndBob()
    try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, groupId: Self.otherGroupId))

    try await groupMemberStore.deleteAllMembersForGroup(groupId: Self.groupId)

    #expect(try await groupMemberStore.getAllRowsForGroup(groupId: Self.groupId) == [])
    #expect(try await groupMemberStore.getMemberCount(groupId: Self.otherGroupId) == 1)
  }

  @Test("getAllRowsForGroup returns the group's rows, tombstones included")
  func getAllRowsForGroup() async throws {
    try await givenCarolLeftAGroupWithUsAndBob()
    try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, groupId: Self.otherGroupId))

    let rows = try await groupMemberStore.getAllRowsForGroup(groupId: Self.groupId)

    #expect(Set(rows.map(\.groupDid)) == [Self.ourGroupDid, Self.bobGroupDid, Self.carolGroupDid])
  }

  @Test("fillAdminDid records the creator on our own row once, and never on another member's")
  func fillAdminDid() async throws {
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))
    #expect(try await groupMemberStore.getAdminDid(groupId: Self.groupId) == nil)

    let first = try await groupMemberStore.fillAdminDid(
      groupId: Self.groupId, adminDid: Self.bobGroupDid)
    let second = try await groupMemberStore.fillAdminDid(
      groupId: Self.groupId, adminDid: Self.carolGroupDid)
    let noRow = try await groupMemberStore.fillAdminDid(
      groupId: Self.otherGroupId, adminDid: Self.bobGroupDid)

    #expect(first == 1)
    #expect(second == 0)
    #expect(noRow == 0)
    #expect(try await groupMemberStore.getAdminDid(groupId: Self.groupId) == Self.bobGroupDid)
    #expect(
      try await groupMemberStore.getMember(groupId: Self.groupId, groupDid: Self.bobGroupDid)?
        .adminDid == nil)
    #expect(try await groupMemberStore.getAdminDid(groupId: Self.otherGroupId) == nil)
  }

  @Test("observeIsCreator is nil without our row, false for another creator, true for ours")
  func observeIsCreator() async throws {
    var updates = groupMemberStore.observeIsCreator(groupId: Self.groupId).makeAsyncIterator()
    #expect(try await updates.next() == .some(nil))

    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    #expect(try await updates.next() == false)

    // A creator who is not us
    try await groupMemberStore.fillAdminDid(groupId: Self.groupId, adminDid: Self.bobGroupDid)
    #expect(try await updates.next() == false)

    // Our own DID as the creator
    try await database.write { db in
      try db.execute(sql: "UPDATE group_members SET admin_did = group_did WHERE is_self = 1")
    }
    #expect(try await updates.next() == true)
  }

  @Test("a stream gives no new result for a write to a column its query does not read")
  func streamSkipsWritesToColumnsItDoesNotRead() async throws {
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    let stream = groupMemberStore.observeIsCreator(groupId: Self.groupId)
    let values = OSAllocatedUnfairLock<[Bool?]>(initialState: [])
    // The reader takes each value as it comes: the stream keeps only the newest one, so a value
    // left unread would be replaced by the next, and the test could not see it
    let reader = Task {
      for try await value in stream {
        values.withLock { $0.append(value) }
        if value == true { return }
      }
    }
    #expect(await waitUntil { values.withLock { $0 } == [false] })

    // The name is no column the query reads; were it one, the reader would get false again
    // before the write after it
    try await groupMemberStore.updateMemberName(
      groupId: Self.groupId, groupDid: Self.ourGroupDid, displayName: "Alicia")
    try await Task.sleep(for: .milliseconds(300))
    try await database.write { db in
      try db.execute(sql: "UPDATE group_members SET admin_did = group_did WHERE is_self = 1")
    }

    try await reader.value
    #expect(values.withLock { $0 } == [false, true])
  }

  @Test("getOtherMemberDidsAddedBy names the current members another DID added, and no others")
  func getOtherMemberDidsAddedBy() async throws {
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, addedByDid: Self.ourGroupDid))
    try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, addedByDid: Self.ourGroupDid))
    try await groupMemberStore.insertMember(
      member("did:key:zDave", isSelf: false, addedByDid: Self.bobGroupDid))
    try await groupMemberStore.insertMember(
      member(
        "did:key:zErin", isSelf: false, groupId: Self.otherGroupId, addedByDid: Self.ourGroupDid))
    try await groupMemberStore.markLeft(
      groupId: Self.groupId, groupDid: Self.carolGroupDid, leftAt: 5_000, reason: "LEFT")

    let added = try await groupMemberStore.getOtherMemberDidsAddedBy(
      groupId: Self.groupId, addedByDid: Self.ourGroupDid)

    #expect(added == [Self.bobGroupDid])
  }

  @Test("getRemovedMemberDids names the tombstones of removals only")
  func getRemovedMemberDids() async throws {
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))
    try await groupMemberStore.insertMember(member(Self.carolGroupDid, isSelf: false))
    try await groupMemberStore.insertMember(member("did:key:zDave", isSelf: false))
    try await groupMemberStore.markLeft(
      groupId: Self.groupId, groupDid: Self.bobGroupDid, leftAt: 5_000, reason: "REMOVED")
    try await groupMemberStore.markLeft(
      groupId: Self.groupId, groupDid: Self.carolGroupDid, leftAt: 5_000, reason: "LEFT")

    #expect(
      try await groupMemberStore.getRemovedMemberDids(groupId: Self.groupId) == [Self.bobGroupDid])
    #expect(try await groupMemberStore.getRemovedMemberDids(groupId: Self.otherGroupId) == [])
  }

  @Test("getOurGroups names each group with our own row once")
  func getOurGroups() async throws {
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false))
    try await groupMemberStore.insertMember(
      member(Self.ourSecondGroupDid, isSelf: true, groupId: Self.otherGroupId))
    try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, groupId: "group-uuid-3"))

    #expect(Set(try await groupMemberStore.getOurGroups()) == [Self.groupId, Self.otherGroupId])
    #expect(try await groupMemberStore.getOurGroups().count == 2)
  }

  @Test("updateMemberName renames the row of that group and DID only, tombstones included")
  func updateMemberName() async throws {
    try await givenCarolLeftAGroupWithUsAndBob()
    try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, groupId: Self.otherGroupId, name: "Carol"))

    try await groupMemberStore.updateMemberName(
      groupId: Self.groupId, groupDid: Self.carolGroupDid, displayName: "Caroline")

    #expect(
      try await groupMemberStore.getMember(groupId: Self.groupId, groupDid: Self.carolGroupDid)?
        .displayName == "Caroline")
    #expect(
      try await groupMemberStore.getMember(
        groupId: Self.otherGroupId, groupDid: Self.carolGroupDid)?.displayName == "Carol")
  }

  @Test("getMembersForGroup gives the members again after each change of the table")
  func membersStreamFollowsChanges() async throws {
    var updates = groupMemberStore.getMembersForGroup(groupId: Self.groupId).makeAsyncIterator()
    #expect(try await updates.next() == [])

    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    #expect(try await updates.next()?.map(\.groupDid) == [Self.ourGroupDid])

    try await groupMemberStore.insertMember(
      member(Self.bobGroupDid, isSelf: false, addedAt: 2_000))
    #expect(try await updates.next()?.map(\.groupDid) == [Self.ourGroupDid, Self.bobGroupDid])

    try await groupMemberStore.markLeft(
      groupId: Self.groupId, groupDid: Self.bobGroupDid, leftAt: 5_000, reason: "LEFT")
    #expect(try await updates.next()?.map(\.groupDid) == [Self.ourGroupDid])
  }

  @Test("a member stream ends with the error of its query, never with an empty list")
  func membersStreamFailsWithItsQuery() async throws {
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
    var updates = groupMemberStore.getMembersForGroup(groupId: Self.groupId).makeAsyncIterator()
    #expect(try await updates.next()?.count == 1)

    // A change the observation sees, after which its query can no longer run
    try await database.write { db in
      try db.execute(sql: "DELETE FROM group_members")
      try db.execute(sql: "DROP TABLE group_members")
    }

    await #expect(throws: DatabaseError.self) { _ = try await updates.next() }
  }

  @Test("a write inside a transaction of the runner rolls back with it")
  func writeJoinsTheTransaction() async throws {
    let transaction = GRDBTransactionRunner(database: database)

    await #expect(throws: TestFailure.self) {
      try await transaction {
        try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true))
        #expect(try await groupMemberStore.getMemberCount(groupId: Self.groupId) == 1)
        throw TestFailure("rolled back")
      }
    }

    #expect(try await groupMemberStore.getMemberCount(groupId: Self.groupId) == 0)
  }

  // MARK: - Support

  private struct GroupAndSelf: Hashable {
    let groupId: String
    let isSelf: Bool
  }

  private struct GroupAndDid: Hashable {
    let groupId: String
    let groupDid: String
  }

  private func givenCarolLeftAGroupWithUsAndBob() async throws {
    try await groupMemberStore.insertMember(member(Self.ourGroupDid, isSelf: true, addedAt: 1_000))
    try await groupMemberStore.insertMember(member(Self.bobGroupDid, isSelf: false, addedAt: 2_000))
    try await groupMemberStore.insertMember(
      member(Self.carolGroupDid, isSelf: false, name: "Caty", addedAt: 3_000))
    #expect(
      try await groupMemberStore.markLeft(
        groupId: Self.groupId, groupDid: Self.carolGroupDid, leftAt: 5_000, reason: "LEFT") == 1)
  }

  private func member(
    _ did: String,
    isSelf: Bool,
    groupId: String = groupId,
    name: String? = nil,
    addedAt: Int64 = 1_000,
    addedByDid: String? = nil
  ) -> GroupMemberRecord {
    GroupMemberRecord(
      groupId: groupId, groupDid: did, displayName: name ?? (isSelf ? "Alice" : "Bobo"),
      isSelf: isSelf, addedAt: addedAt, addedByDid: addedByDid)
  }
}
