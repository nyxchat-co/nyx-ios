import Foundation
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

private let groupID = "group-uuid-1"
private let us = "did:key:zOurGroupDid000000000"
private let ourOther = "did:key:zOurGroupDid111111111"
private let bob = "did:key:zBobGroupDid000000000"
private let carol = "did:key:zCarolGroupDid00000000"
private let dave = "did:key:zDaveGroupDid000000000"
private let mallory = "did:key:zMalloryGroupDid00000"

/// A leave that must hand nothing on.
private struct UnableSuccessor: Sendable, CustomTestStringConvertible {
  let testDescription: String
  let names: String
  var admin = us
  var linked = false
  var heard = false
}

struct UnheededName: Sendable, CustomTestStringConvertible {
  let testDescription: String
  let leaver: String
  let names: String
  var via = false
  var channel = InboundChannel.ratchet
  var recorded: String?
}

/// The admin who leaves names the next one (`docs/protocols/groups.md`, "Handing the group over"),
/// as the other members take it: over the real inbound group handler and `GroupRepositoryImpl`.
///
/// Bob is the admin of the group we are in, with Carol and Dave.
@Suite("Group admin handover", .timeLimit(.minutes(1)))
struct GroupRepositoryImplHandoverTests {
  private let harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
  }

  private init(harness: GroupHarness) {
    self.harness = harness
  }

  @Test(
    "hands the group to the member the admin's leave names, starts the name and picture again and says so"
  )
  func handsTheGroupOn() async throws {
    try await givenGroup(admin: bob)
    try await harness.conversations.setGroupName(conversationId: groupID, name: "Projekat", rev: 4)
    try await harness.conversations.setAvatar(conversationId: groupID, jpeg: Data([1]), rev: 2)

    try await leave(bob, names: carol)

    #expect(try await leftReason(bob) == "LEFT")
    #expect(try await admin() == carol)
    #expect(try await revisions() == [0, 0])
    #expect(try await lines() == [left(bob), newAdmin(carol)])
  }

  @Test("keeps the name and picture revisions when the new admin is us, and says it is us, once")
  func handsTheGroupToUs() async throws {
    try await givenGroup(admin: bob)
    try await harness.conversations.setGroupName(conversationId: groupID, name: "Projekat", rev: 4)
    try await harness.conversations.setAvatar(conversationId: groupID, jpeg: Data([1]), rev: 2)

    try await leave(bob, names: us)
    try await leave(bob, names: dave)

    #expect(try await admin() == us)
    #expect(try await revisions() == [4, 2])
    #expect(try await lines() == [left(bob), newAdmin(us)])
  }

  @Test(
    "takes the name of the next admin from nobody's word but the admin's own phone",
    arguments: [
      UnheededName(
        testDescription: "a linked device's copy of the leave", leaver: bob, names: carol,
        via: true),
      UnheededName(
        testDescription: "a frame outside the ratchet", leaver: bob, names: carol,
        channel: InboundChannel.bare, recorded: bob),
      UnheededName(
        testDescription: "a member who is not the admin", leaver: dave, names: carol,
        recorded: carol),
      UnheededName(
        testDescription: "a name that is no member", leaver: bob, names: mallory,
        recorded: mallory),
      UnheededName(
        testDescription: "our DID in another group", leaver: bob, names: ourOther,
        recorded: ourOther),
    ])
  func heedsOnlyTheAdminsPhone(_ name: UnheededName) async throws {
    try await givenGroup(admin: bob)

    try await leave(name.leaver, names: name.names, via: name.via, channel: name.channel)

    #expect(try await leftReason(name.leaver) == "LEFT")
    #expect(try await row(name.leaver)?.adminDid == name.recorded)
    #expect(try await admin() == bob)
    #expect(try await lines() == [left(name.leaver)])
  }

  @Test("takes no name once the leaver's own phone has been heard without one")
  func takesNoLaterName() async throws {
    try await givenGroup(admin: bob)
    try await leave(bob)

    try await leave(bob, names: carol)

    #expect(try await admin() == bob)
    #expect(try await row(bob)?.adminDid == bob)
    #expect(try await lines() == [left(bob)])
  }

  @Test(
    "takes the name from the admin's phone for a month after a linked device's leave, and not after",
    arguments: [(29, true), (31, false)])
  func takesThePhonesNameForAMonth(days: Int, taken: Bool) async throws {
    try await givenGroup(admin: bob)
    try await leave(bob, via: true)
    harness.clock.advance(by: .seconds(days * 24 * 60 * 60))

    try await leave(bob, names: carol)

    #expect(try await admin() == (taken ? carol : bob))
  }

  @Test("follows the names in whatever order the leaves come")
  func followsTheNames() async throws {
    try await givenGroup(admin: bob)

    // Carol was named by Bob and left again before Bob's leave reached us
    try await leave(carol, names: dave)
    #expect(try await admin() == bob)
    try await leave(bob, names: carol)

    #expect(try await admin() == dave)
    let lines = try await lines()
    #expect(Set(lines.dropLast()) == [left(carol), left(bob)])
    #expect(lines.last == newAdmin(dave))
  }

  @Test("leaves a group without an admin when the one named has left and named nobody")
  func endsWithoutAnAdmin() async throws {
    try await givenGroup(admin: bob)

    try await leave(carol)
    try await leave(bob, names: carol)

    #expect(try await admin() == carol)
    let lines = try await lines()
    #expect(lines.count == 2)
    #expect(Set(lines) == [left(carol), left(bob)])
  }

  @Test("hands the group on once a roster names the admin who had left")
  func handsOnAfterARoster() async throws {
    // We joined through Dave, and no invite or roster has named the admin yet
    try await givenGroup(admin: nil, addedBy: dave)
    try await leave(bob, names: carol)

    var body = JSONObject()
    body.put("group_id", groupID)
    body.put(
      "members",
      rosterMembers(
        [("Alice", us), ("Dave", dave), ("Bobo", bob), ("Caty", carol)], admin: bob))
    try await receive(.groupMembers, from: dave, body: body)

    #expect(try await admin() == carol)
  }

  @Test("applies the removals of every admin the group went through")
  func appliesTheRemovalsOfEveryAdmin() async throws {
    try await givenGroup(admin: bob)
    // Carol was the admin in between and removed Dave, and that reached us before either leave
    try await remove(from: carol, dave)
    try await leave(carol, names: us)
    #expect(try await row(dave)?.leftAt == nil, "kept, not applied")

    try await leave(bob, names: carol)

    #expect(try await admin() == us)
    #expect(try await leftReason(dave) == "REMOVED")
    #expect(try await kept().isEmpty)
  }

  @Test("hands the group on once the member the leave named has moved to the DID it named")
  func handsOnAfterAMove() async throws {
    let moved = "did:key:zCarolMailboxDid000000"
    try await givenGroup(admin: bob)
    try await leave(bob, names: moved)
    #expect(try await admin() == bob)

    try await harness.members.moveDid(groupId: groupID, from: carol, to: moved, at: 5_000)
    await harness.repository.settleAdmin(groupId: groupID)

    #expect(try await admin() == moved)
  }

  @Test(
    "keeps the session with an admin who left from a linked device until their own phone is heard")
  func keepsTheAdminsSession() async throws {
    try await givenGroup(admin: bob)

    try await leave(bob, via: true)
    #expect(peersRemoved().isEmpty)

    try await leave(bob, names: carol)

    #expect(try await admin() == carol)
    #expect(peersRemoved() == [[bob]])
  }

  @Test("forgets the session kept for an admin after thirty days, and at once for anybody else")
  func forgetsAKeptSession() async throws {
    try await givenGroup(admin: bob)
    try await leave(dave, via: true)
    #expect(peersRemoved() == [[dave]])
    try await leave(bob, via: true)

    _ = try groupSuccess(await harness.repository.deleteKeysOfEndedMemberships(endedBefore: 0))
    #expect(peersRemoved() == [[dave]])

    harness.clock.advance(by: .seconds(30 * 24 * 60 * 60 + 1))
    _ = try groupSuccess(await harness.repository.deleteKeysOfEndedMemberships(endedBefore: 0))
    #expect(peersRemoved().contains([bob]))
  }

  @Test(
    "applies the removal the next admin sent ahead of the leave, and keeps the one of a member who never became it"
  )
  func appliesAKeptRemoval() async throws {
    try await givenGroup(admin: bob)
    try await remove(from: carol, dave)
    try await remove(from: dave, carol)
    #expect(try await row(dave)?.leftAt == nil, "kept, not applied")

    try await leave(bob, names: carol)

    #expect(try await leftReason(dave) == "REMOVED")
    #expect(try await row(carol)?.leftAt == nil)
  }

  @Test("drops a removal nobody became admin for after thirty days")
  func dropsAnOldRemoval() async throws {
    try await givenGroup(admin: bob)
    let maxAge = AppConstants.Group.pendingRemovalMaxAge.wholeMilliseconds
    try await harness.pendingRemovals.insert(
      GroupPendingRemovalRecord(
        groupId: groupID, senderDid: carol, removedDid: dave,
        receivedAt: GroupHarness.now - maxAge - 1_000))
    try await remove(from: dave, carol)

    _ = try groupSuccess(await harness.repository.deleteKeysOfEndedMemberships(endedBefore: 0))

    #expect(try await kept().map(\.senderDid) == [dave])
    try await leave(bob, names: carol)
    #expect(try await row(dave)?.leftAt == nil)
  }

  @Test("sends earlier removals to a member a roster adds only while nobody handed us the group")
  func sendsEarlierRemovalsOnlyAsCreator() async throws {
    let cases: [(creator: Bool, owed: [String])] = [(true, [mallory]), (false, [])]
    for (creator, owed) in cases {
      let harness = try GroupHarness()
      // Nothing goes out, so the queue shows what is owed
      harness.webSocket.connected = false
      let suite = GroupRepositoryImplHandoverTests(harness: harness)
      try await suite.givenGroup(admin: creator ? us : bob, addedBy: creator ? nil : bob)
      try await harness.members.markLeft(
        groupId: groupID, groupDid: dave, leftAt: 3_000, reason: "REMOVED")
      // A leave that names us hands a creator nothing
      try await suite.leave(bob, names: us)

      var body = JSONObject()
      body.put("group_id", groupID)
      body.put(
        "members",
        rosterMembers([("Alice", us), ("Caty", carol), ("Mal", mallory)], admin: us))
      try await suite.receive(.groupMembers, from: carol, body: body)

      #expect(try await harness.removeOutbox.getAllQueued().map(\.recipientDid) == owed)
    }
  }

  // MARK: - Naming the next admin

  @Test(
    "names the next admin in every frame of the leave, tells them first and keeps the name for the retries"
  )
  func namesTheNextAdmin() async throws {
    try await givenGroup(admin: us, addedBy: nil)
    try await harness.members.markKnowsUsAdmin(ourDid: us, did: carol)
    harness.webSocket.connected = false

    _ = try groupSuccess(
      await harness.repository.leaveGroup(groupId: groupID, eraseMine: true, successor: carol))

    let queued = try await harness.leaveOutbox.getQueued(groupId: groupID)
    #expect(queued.map(\.successorDid) == [carol, carol, carol])

    harness.webSocket.connected = true
    _ = try groupSuccess(await harness.repository.resendPendingLeave(groupId: groupID))

    let shared = try #require(
      try JSONObject(
        parsing: String(
          decoding: try Fixtures.data("group_handover_fixture.json"), as: UTF8.self)
      ).optJSONObject("group_leave_admin")?.optJSONObject("body"))
    let packs = harness.navia.packs
    // Bob was queued first, and Carol is told first all the same
    #expect(packs.map(\.to) == [carol, bob, dave])
    for pack in packs {
      let body = try #require(try packedJSON(pack.message).optJSONObject("body"))
      #expect(Set(body.keys) == Set(shared.keys))
      #expect(body.optString("admin") == carol)
    }
  }

  @Test("leaves nothing when the member named cannot take over")
  func refusesAMemberWhoCannotTakeOver() async throws {
    let cases: [UnableSuccessor] = [
      UnableSuccessor(testDescription: "a member whose app never said it knows", names: bob),
      UnableSuccessor(testDescription: "a member who left", names: dave),
      UnableSuccessor(testDescription: "we are not the admin", names: carol, admin: bob),
      UnableSuccessor(testDescription: "a linked device", names: carol, linked: true),
      UnableSuccessor(testDescription: "a leave another device made", names: carol, heard: true),
    ]
    for one in cases {
      let harness = try GroupHarness()
      let suite = GroupRepositoryImplHandoverTests(harness: harness)
      let sync = RecordingSync()
      harness.repository.setSyncRecorder(sync)
      try await suite.givenGroup(admin: one.admin)
      try await harness.members.markKnowsUsAdmin(ourDid: us, did: carol)
      try await harness.members.markKnowsUsAdmin(ourDid: us, did: dave)
      try await harness.members.markLeft(
        groupId: groupID, groupDid: dave, leftAt: 3_000, reason: "LEFT")
      if one.linked { try await suite.becomeLinked() }

      let result = await harness.repository.leaveGroup(
        groupId: groupID, eraseMine: false,
        heard: one.heard ? HeardAction(id: "h", at: .max) : nil, successor: one.names)

      #expect(
        result.groupFailure == (one.linked ? .adminOnMainDevice : .successorUnavailable),
        "\(one.testDescription)")
      #expect(try await harness.members.getSelfMember(groupId: groupID) != nil)
      #expect(try await harness.leaveOutbox.getQueued(groupId: groupID).isEmpty)
      #expect(sync.calls.isEmpty, "\(one.testDescription)")
    }
  }

  @Test(
    "a linked device does not leave a group the account administers, and holds its frames when the main device did"
  )
  func aLinkedDeviceHoldsItsLeave() async throws {
    try await givenGroup(admin: us, addedBy: nil)
    try await becomeLinked()

    let own = await harness.repository.leaveGroup(groupId: groupID)

    #expect(own.groupFailure == .adminOnMainDevice)

    _ = try groupSuccess(
      await harness.repository.leaveGroup(
        groupId: groupID, eraseMine: false, heard: HeardAction(id: "main", at: .max),
        successor: nil))

    let free = GroupHarness.now + AppConstants.Group.linkedAdminLeaveHold.wholeMilliseconds
    let queued = try await harness.leaveOutbox.getQueued(groupId: groupID)
    #expect(queued.count == 3)
    #expect(queued.allSatisfy { $0.successorDid == nil })
    #expect(try await harness.leaveOutbox.getHeldUntil(now: GroupHarness.now) == [free])
    #expect(harness.absence.wakes == [free])
    #expect(harness.navia.packs.isEmpty)
    #expect(
      try groupSuccess(await harness.repository.resendPendingLeave(groupId: groupID))
        == GroupFanOutResult(sent: 0, queued: 3, held: 3))

    harness.clock.advance(by: AppConstants.Group.linkedAdminLeaveHold)

    #expect(
      try groupSuccess(await harness.repository.resendPendingLeave(groupId: groupID))
        == GroupFanOutResult(sent: 3, queued: 0))
  }

  @Test(
    "a leave that was cut off names the member picked then, and nobody once they cannot take over")
  func finishesALeaveWithThePick() async throws {
    for able in [true, false] {
      let harness = try GroupHarness()
      let suite = GroupRepositoryImplHandoverTests(harness: harness)
      let sync = RecordingSync()
      harness.repository.setSyncRecorder(sync)
      try await suite.givenGroup(admin: us, addedBy: nil)
      if able { try await harness.members.markKnowsUsAdmin(ourDid: us, did: carol) }
      let at = try #require(try await harness.members.getSelfMember(groupId: groupID)?.addedAt)
      sync.leaves.withLock {
        $0 = [QueuedLeave(groupId: groupID, erase: false, at: at, successor: carol)]
      }

      await harness.repository.finishLeaves(from: nil)

      #expect(try await harness.members.getSelfMember(groupId: groupID) == nil, "able=\(able)")
      #expect(sync.calls.first?.hasSuffix("to=\(carol)") == able, "able=\(able)")
      let named = try harness.navia.packs.map {
        try #require(try packedJSON($0.message).optJSONObject("body")).optString(
          "admin", fallback: "")
      }
      #expect(named == Array(repeating: able ? carol : "", count: 3), "able=\(able)")
    }
  }

  @Test(
    "looks again for an admin who left, where nothing did after the member named had moved here")
  func settlesTheAdminLeftUnsettled() async throws {
    try await givenGroup(admin: bob)
    // The state a lock leaves between the move and the look that follows it
    try await harness.members.markLeft(
      groupId: groupID, groupDid: bob, leftAt: 3_000, reason: "LEFT")
    try await harness.members.nameSuccessor(
      groupId: groupID, groupDid: bob, named: carol, leftSince: 0)
    #expect(try await admin() == bob)

    await harness.repository.settleAdmins()

    #expect(try await admin() == carol)
    #expect(try await lines() == [newAdmin(carol)])
  }

  @Test("says who administers the group: who can take over from us, and that it was handed to us")
  func saysWhoAdministers() async throws {
    try await givenGroup(admin: us)
    try await harness.members.markKnowsUsAdmin(ourDid: us, did: carol)
    try await harness.members.markKnowsUsAdmin(ourDid: us, did: dave)
    try await harness.members.markLeft(
      groupId: groupID, groupDid: dave, leftAt: 3_000, reason: "LEFT")

    #expect(
      try await whoAdministers()
        == GroupAdmin(isUs: true, successors: [carol], unable: [bob], handedToUs: true))

    try await becomeLinked()
    #expect(try await whoAdministers()?.onMainDevice == false)
  }

  @Test("says a group has no admin once the one recorded has left")
  func saysThereIsNoAdmin() async throws {
    try await givenGroup(admin: bob)
    #expect(try await whoAdministers() == GroupAdmin())

    try await harness.members.markLeft(
      groupId: groupID, groupDid: bob, leftAt: 3_000, reason: "LEFT")

    #expect(try await whoAdministers() == GroupAdmin(isGone: true))
  }

  @Test("keeps naming the DID we left a handed group from, and owes its leave from it")
  func keepsTheDidOfAHandedGroup() async throws {
    try await givenGroup(admin: us, addedBy: nil)
    try await harness.members.markKnowsUsAdmin(ourDid: us, did: carol)
    harness.webSocket.connected = false
    let ended = EndedGroupMembershipStore(database: harness.database)
    let routing = MediatorRoutingRepositoryImpl(
      conversationStore: harness.conversations, groupMemberStore: harness.members,
      endedMemberships: ended, mediatorAuthAdvertiser: harness.advertiser)

    _ = try groupSuccess(
      await harness.repository.leaveGroup(groupId: groupID, eraseMine: false, successor: carol))

    #expect(try await whoAdministers()?.isUs == false)
    #expect(try await harness.repository.getGroupsWithPendingLeave() == [groupID])
    #expect(try await harness.repository.getPendingLeaveDids(groupId: groupID) == [us])
    #expect(try await routing.conversationReceiveDids().isEmpty)
    #expect(try await routing.endedGroupReceiveDids() == [us])

    try await ended.markKeysDeleted(ourGroupDid: us, deletedAt: 1)
    #expect(try await routing.endedGroupReceiveDids().isEmpty)
  }

  // MARK: - Helpers

  private func whoAdministers() async throws -> GroupAdmin? {
    for try await admin in harness.repository.observeGroupAdmin(groupId: groupID) { return admin }
    return nil
  }

  /// Makes this device a linked one: the account's main device is another.
  private func becomeLinked() async throws {
    try await harness.testDatabase.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "l-ours",
        linkPeerDid: "l-main"))
  }

  /// Our own row recording `admin`, Bob, Carol and Dave, and a group conversation naming all four.
  private func givenGroup(admin: String?, addedBy: String? = bob) async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: groupID, groupDid: us, displayName: "Alice", isSelf: true, addedAt: 1_000,
        addedByDid: addedBy, adminDid: admin))
    for (did, name) in [(bob, "Bobo"), (carol, "Caty"), (dave, "Dave")] {
      try await harness.members.insertMember(
        GroupMemberRecord(
          groupId: groupID, groupDid: did, displayName: name, isSelf: false, addedAt: 2_000))
    }
    let participants = [us, bob, carol, dave].map {
      participant($0, $0, isCurrentUser: $0 == us)
    }
    try await harness.conversations.insertConversation(
      conversationRecord(
        id: groupID, type: .group, name: "Projekat", participants: participants))
  }

  private func receive(
    _ type: DIDCommType, from: String, body: JSONObject, via: Bool = false,
    channel: String = InboundChannel.ratchet
  ) async throws {
    var frame = try packedJSON(
      groupFrame(type, id: UUID().uuidString, from: from, body: body))
    frame.put(InboundChannel.fieldChannel, channel)
    if via { frame.put(InboundMessageJson.fieldVia, "did:key:zLaptop") }
    try await harness.handle(try #require(frame.serialized()))
  }

  private func leave(
    _ from: String, names: String? = nil, via: Bool = false,
    channel: String = InboundChannel.ratchet
  ) async throws {
    var body = JSONObject()
    body.put("group_id", groupID)
    if let names { body.put("admin", names) }
    try await receive(.groupLeave, from: from, body: body, via: via, channel: channel)
  }

  private func remove(from: String, _ did: String) async throws {
    try await receive(
      .groupRemove, from: from, body: jsonObject(["group_id": groupID, "did": did]))
  }

  private func row(_ did: String) async throws -> GroupMemberRecord? {
    try await harness.members.getMember(groupId: groupID, groupDid: did)
  }

  private func leftReason(_ did: String) async throws -> String? {
    try await row(did)?.leftReason
  }

  private func admin() async throws -> String? {
    try await harness.members.getAdminDid(groupId: groupID)
  }

  private func kept() async throws -> [GroupPendingRemovalRecord] {
    try await harness.pendingRemovals.getForGroup(groupId: groupID)
  }

  private func revisions() async throws -> [Int64] {
    let conversation = try #require(
      try await harness.conversations.getConversationById(groupID))
    return [conversation.nameRev, conversation.avatarRev]
  }

  /// The member lines of the chat, in the order they read.
  private func lines() async throws -> [SystemLine] {
    let rows = try await first(harness.messages.getMessagesForConversation(groupID)) ?? []
    return rows.compactMap { SystemLineCodec.decode($0.content) }
  }

  private func left(_ did: String) -> SystemLine {
    .memberChanged(event: .left, memberDid: did, byDid: nil)
  }

  private func newAdmin(_ did: String) -> SystemLine {
    .memberChanged(event: .admin, memberDid: did, byDid: nil)
  }

  /// The members whose sessions were dropped, one list for each time.
  private func peersRemoved() -> [[String]] {
    harness.naviaRepository.calls.compactMap { call in
      if case .ratchetPeersRemoved(_, let members) = call { members } else { nil }
    }
  }
}
