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

  private var messages: MessageStore { MessageStore(database: storage.database) }

  private func catchUp(draw: Double = 0, restoredAt: Int64? = nil) -> GroupCatchUp {
    GroupCatchUp(
      members: storage.groupMembers, rosterOutbox: rosterOutbox, removeOutbox: removeOutbox,
      leaveOutbox: GroupLeaveOutboxStore(database: storage.database), messages: messages,
      preferences: preferences,
      history: FixedRestoredHistory(restoredAt), clock: clock,
      draw: { draw })
  }

  @Test("brings the time of a leave that is held, and of one somebody else queues")
  func heldLeavesAreDue() async throws {
    let leaves = GroupLeaveOutboxStore(database: storage.database)
    let held = Self.now + 600_000
    try await leaves.enqueue([
      GroupLeaveOutboxRecord(
        groupId: Self.group, recipientDid: Self.back, ourGroupDid: Self.ours, queuedAt: Self.now)
    ])
    try await leaves.setDelay(groupId: Self.group, ourGroupDid: Self.ours, notBefore: held)
    let catchUp = catchUp()

    var due = try await catchUp.due().makeAsyncIterator()

    #expect(await due.next() == held)
    catchUp.wakeAt(Self.now + 5_000)
    #expect(await due.next() == Self.now + 5_000)
  }

  private func member(
    _ did: String, addedAt: Int64 = longAgo, leftAt: Int64? = nil, reason: String? = nil,
    creator: String? = nil, addedBy: String? = nil
  ) async throws {
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.group, groupDid: did, displayName: "Name", isSelf: did == Self.ours,
        addedAt: addedAt, addedByDid: addedBy, leftAt: leftAt, leftReason: reason,
        adminDid: creator))
  }

  /// A group in which, while `back` was away, one member joined, one was removed and one left.
  private func givenGroup(creator: String?, ourAddedAt: Int64 = longAgo) async throws {
    try await member(Self.ours, addedAt: ourAddedAt, creator: creator)
    try await member(Self.back)
    try await member(Self.joined, addedAt: Self.now - 30 * Self.day)
    try await member(Self.removed, leftAt: Self.now - 28 * Self.day, reason: "REMOVED")
    try await member(Self.left, leftAt: Self.now - 25 * Self.day, reason: "LEFT")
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

  @Test(
    "in a group handed to us, a member who is back is sent removals only once it has said it knows us"
  )
  func handedGroupTellsRemovalsToWhoKnowsUs() async throws {
    try await member(Self.ours, creator: Self.ours, addedBy: Self.joined)
    try await member(Self.back)
    try await member(Self.removed, leftAt: Self.now - 28 * Self.day, reason: "REMOVED")

    try await heard(catchUp())
    #expect(try await removeOutbox.getAllQueued().isEmpty)

    _ = try await storage.groupMembers.markKnowsUsAdmin(ourDid: Self.ours, did: Self.back)
    try await heard(catchUp())
    #expect(try await removeOutbox.getAllQueued().map(\.removedDid) == [Self.removed])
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

  @Test("this device is just back for a month after an absence, never after the update alone")
  func justBack() {
    #expect(!catchUp().isJustBack())

    clock.advance(by: AppConstants.Group.catchUpAbsence)
    #expect(catchUp().isJustBack())

    for _ in 0..<2 {
      clock.advance(by: AppConstants.Group.catchUpLookBack / 2)
      _ = catchUp().isJustBack()
    }
    #expect(!catchUp().isJustBack())
  }

  /// Everybody in a group of 100 writes once in five weeks, and nothing tells a member who was
  /// there and only read from one who was away.
  @Test("a quiet member is told of a change once, and not while the mediator still holds it")
  func quietGroup() async throws {
    let quiet = (1...98).map { "did:key:zQuiet\($0)" }
    let lastWrote = Self.now - 35 * Self.day
    let catchUp = catchUp()
    func everybodyWrites(previousAt: Int64) async throws {
      for did in quiet {
        try await catchUp.heard(ourDid: Self.ours, memberDid: did, previousAt: previousAt)
      }
    }
    try await member(Self.ours, creator: Self.ours)
    for did in quiet { try await member(did) }
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.group, displayName: "Group", participants: "[]", timestamp: lastWrote,
        type: "GROUP"))
    try await givenMessages(of: quiet, at: lastWrote)
    let due = try await catchUp.due()

    // Somebody left ten days ago: the leave waits for them at the mediator
    try await member(Self.left, leftAt: Self.now - 10 * Self.day, reason: "LEFT")
    try await everybodyWrites(previousAt: lastWrote)
    #expect(try await rosters().isEmpty)
    #expect(try await removeOutbox.getAllQueued().isEmpty)

    // Somebody else was removed 33 days ago: one frame to each of the 98, with no member list
    try await member(Self.removed, leftAt: Self.now - 33 * Self.day, reason: "REMOVED")
    try await everybodyWrites(previousAt: lastWrote)
    let removals = try await removeOutbox.getAllQueued()
    #expect(try await rosters().isEmpty)
    #expect(removals.count == 98)
    #expect(Set(removals.map(\.recipientDid)) == Set(quiet))
    #expect(removals.allSatisfy { $0.removedDid == Self.removed })

    // Five weeks later they write again, and have been told
    for row in removals {
      try await removeOutbox.remove(
        groupId: row.groupId, removedDid: row.removedDid, recipientDid: row.recipientDid)
    }
    try await givenMessages(of: quiet, at: Self.now)
    clock.advance(by: .seconds(20 * 24 * 60 * 60))
    _ = catchUp.isJustBack()
    clock.advance(by: .seconds(15 * 24 * 60 * 60))
    try await everybodyWrites(previousAt: Self.now)
    #expect(try await rosters().isEmpty)
    #expect(try await removeOutbox.getAllQueued().isEmpty)

    _ = try await catchUp.due()
    #expect(await due.reduce(0) { count, _ in count + 1 } == 98)
  }

  @Test("a removal names a member who moved by the DID the one who is back still knows")
  func removedAfterAMove() async throws {
    try await givenGroup(creator: Self.ours)
    for (old, new) in [("zOld", "zNew"), ("zOldHere", "zHere")] {
      try await member("did:key:\(old)")
      try await storage.groupMembers.moveDid(
        groupId: Self.group, from: "did:key:\(old)", to: "did:key:\(new)",
        at: Self.now - 30 * Self.day)
    }
    try await storage.groupMembers.markLeft(
      groupId: Self.group, groupDid: "did:key:zNew", leftAt: Self.now - 5 * Self.day,
      reason: "REMOVED")

    try await heard(catchUp())

    #expect(
      Set(try await removeOutbox.getAllQueued().map(\.removedDid))
        == [Self.removed, Self.left, "did:key:zOld"])
  }

  @Test("a member who joined after somebody moved is not told of the DID it moved from")
  func joinedAfterAMove() async throws {
    try await member(Self.ours, creator: Self.ours)
    try await member(Self.back, addedAt: Self.now - 45 * Self.day)
    try await member("did:key:zOld")
    try await storage.groupMembers.moveDid(
      groupId: Self.group, from: "did:key:zOld", to: "did:key:zNew", at: Self.now - 50 * Self.day)
    try await storage.groupMembers.markLeft(
      groupId: Self.group, groupDid: "did:key:zNew", leftAt: Self.now - 30 * Self.day,
      reason: "REMOVED")

    try await heard(catchUp())

    #expect(try await removeOutbox.getAllQueued().map(\.removedDid) == ["did:key:zNew"])
  }

  @Test("a device that does not know the creator stays silent")
  func unknownCreator() async throws {
    try await givenGroup(creator: nil, ourAddedAt: Self.now - 5 * Self.day)

    try await heard(catchUp())

    #expect(try await rosters().isEmpty)
  }

  @Test("a member who is back is answered by the main device alone")
  func linkedDeviceIsSilent() async throws {
    try await givenGroup(creator: Self.ours)
    let directory = StoreRatchetPeerDirectory(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      groupInviteStore: GroupInviteStore(database: storage.database),
      messageStore: messages, contactStore: storage.contacts, deviceStore: storage.deviceStore,
      history: FixedRestoredHistory(nil), devices: storage.devices, groupCatchUp: catchUp())
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:link",
        linkPeerDid: "did:peer:theirs"))

    try await directory.peerIsBack(
      ourDid: Self.ours, peerDid: Self.back, previousAt: Self.lastHeard)
    #expect(try await rosters().isEmpty)

    try await storage.deviceStore.deleteOwnDevice(id: "d1")
    try await directory.peerIsBack(
      ourDid: Self.ours, peerDid: Self.back, previousAt: Self.lastHeard)
    #expect(try await rosters() == [Self.back])
  }

  /// The last message of each of `members` in the group, sent at `at`.
  private func givenMessages(of members: [String], at time: Int64) async throws {
    for did in members {
      try await messages.insertMessage(
        MessageRecord(
          id: "\(did)-\(time)", wireId: "\(did)-\(time)", conversationId: Self.group,
          senderId: did, content: "hi", timestamp: time, status: "DELIVERED", type: "TEXT"))
    }
  }
}
