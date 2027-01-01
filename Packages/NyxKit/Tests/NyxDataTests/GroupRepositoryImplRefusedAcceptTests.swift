import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// An accept we refuse, on both sides (`docs/protocols/groups.md`, "A refused accept"): what the
/// inviter sends the accepter, and what the accepter's device does with it. Each side is the real
/// repository over its own database, and the frame one packs is the frame the other handles.
/// Ported from nyx-android's `GroupRepositoryImplRefusedAcceptTest`.
@Suite(.timeLimit(.minutes(2)))
struct GroupRepositoryImplRefusedAcceptTests {
  static let g1 = "group-uuid-1"
  static let alice = "did:key:zAliceGroupDid0000000"
  static let bob = "did:key:zBobGroupDid000000000"
  static let bobBefore = "did:key:zBobOldGroupDid000000"
  static let carol = "did:key:zCarolGroupDid00000000"
  static let dave = "did:key:zDaveGroupDid000000000"
  static let erin = "did:key:zErinGroupDid000000000"
  static let erinBefore = "did:key:zErinOldGroupDid0000000"
  static let erinPairwise = "did:key:zErinPairwise00000000"
  static let fred = "did:key:zFredGroupDid000000000"
  static let gina = "did:key:zGinaGroupDid000000000"
  static let erinAgain = "did:key:zErinNewGroupDid0000000"
  static let bobPairwise = "did:key:zBobPairwise000000000"
  static let nonce = "nonce-erin"

  let inviter: GroupHarness
  let invitee: GroupHarness

  init() throws {
    inviter = try GroupHarness()
    invitee = try GroupHarness()
  }

  // MARK: The inviter

  @Test("the creator answers a refused accept with a removal that closes the group for them")
  func creatorRemoves() async throws {
    try await group(inviter, own: Self.alice, creator: Self.alice, others: Self.full(with: []))
    try await invite(inviter, from: Self.alice)
    try await joined(invitee, inviter: Self.alice, creator: Self.alice)
    let rows = try await allRows(inviter)

    try await inviter.handle(accept(from: Self.erin))

    // One removal of Erin, to Erin alone, and nothing about the group changed here
    try #require(inviter.navia.packs.map(\.to) == [Self.erin])
    let pack = inviter.navia.packs[0]
    let frame = try packedJSON(pack.message)
    #expect(frame.optString("type") == DIDCommType.groupRemove.rawValue)
    #expect(frame.optString("from") == Self.alice)
    #expect(texts(frame.optJSONArray("to")) == [Self.erin])
    #expect(frame.optJSONObject("body")?.optString("did") == Self.erin)
    #expect(try await allRows(inviter) == rows)
    #expect(try await status(inviter) == ConversationStatus.active.rawValue)
    #expect(try await inviter.removeOutbox.getQueued(groupId: Self.g1).isEmpty)

    // And their device closes the group with it
    try await invitee.handle(pack.message)
    #expect(try await status(invitee) == ConversationStatus.closed.rawValue)
  }

  @Test(
    "a member who did not create the group says refused, which closes the group for them",
    arguments: [false, true])
  func memberSaysRefused(removedBefore: Bool) async throws {
    // Refused because the group is full, or because the creator removed the contact
    let others = removedBefore ? [Self.carol] : Self.full(with: [Self.carol])
    try await group(inviter, own: Self.bob, creator: Self.carol, others: others)
    if removedBefore { try await removedContact(inviter) }
    try await invite(inviter, from: Self.bob)
    try await joined(invitee, inviter: Self.bob, creator: Self.carol)
    let rows = try await allRows(inviter)

    try await inviter.handle(accept(from: Self.erin))

    // One frame of its own from Bob, to Erin alone, while Bob stays in the group under a DID he
    // keeps
    try #require(inviter.navia.packs.map(\.to) == [Self.erin])
    let pack = inviter.navia.packs[0]
    let frame = try packedJSON(pack.message)
    #expect(frame.optString("type") == DIDCommType.groupRefused.rawValue)
    #expect(frame.optString("from") == Self.bob)
    #expect(texts(frame.optJSONArray("to")) == [Self.erin])
    #expect(frame.optJSONObject("body")?.optString("group_id") == Self.g1)
    #expect(try await allRows(inviter) == rows)
    #expect(try await status(inviter) == ConversationStatus.active.rawValue)
    #expect(try await inviter.leaveOutbox.getQueued(groupId: Self.g1).isEmpty)
    // Bob's own DID is not given up, with the mark that paid for the frame
    #expect(inviter.funding.forgotten.isEmpty)

    // And their device closes the group with it, as after a removal
    try await invitee.handle(pack.message)
    #expect(try await status(invitee) == ConversationStatus.closed.rawValue)
    // It reads as a removal, and bars no later invite
    var removedFrom = invitee.repository.getGroupsWeWereRemovedFrom().makeAsyncIterator()
    #expect(try await removedFrom.next() == [Self.g1])
    #expect(!(try await invitee.endedMemberships.wereWeRemovedFrom(groupId: Self.g1)))
    #expect(invitee.advertiser.advertisedLater == [Self.erin])
    #expect(invitee.navia.packs.isEmpty)
  }

  @Test("the same inviter's next invite goes through once the full group has room")
  func invitedAgain() async throws {
    // Given Bob refused us into a full group, and our side closed it
    try await group(
      inviter, own: Self.bob, creator: Self.carol, others: Self.full(with: [Self.carol]))
    try await invite(inviter, from: Self.bob)
    try await joined(invitee, inviter: Self.bob, creator: Self.carol)
    try await inviter.handle(accept(from: Self.erin))
    try await invitee.handle(try #require(inviter.navia.packs.first).message)
    inviter.clearCalls()

    // When a member leaves, Bob invites us again and we accept
    try await inviter.handle(
      groupFrame(
        .groupLeave, id: "leave-member", from: "did:key:zMember1",
        body: jsonObject(["group_id": Self.g1])))
    try await invite(inviter, from: Self.bob, nonce: "nonce-again")
    try await invitee.conversations.insertConversation(
      directConversation(
        "direct-bob", ourDid: Self.erinPairwise, peerDid: Self.bobPairwise, peerName: "Bob",
        ourName: "Erin"))
    invitee.navia.mint(Self.erinAgain)
    var body = jsonObject([
      "group_id": Self.g1, "did": Self.bob, "nonce": "nonce-again", "group_name": "Projekat",
      "inviter_name": "Bob",
    ])
    body.put("admin_did", Self.carol)
    try await invitee.handle(
      groupFrame(
        .groupInvite, id: "invite-again", from: Self.bobPairwise, to: [Self.erinPairwise],
        body: body))
    let again = try #require(
      try await invitee.invites.findIncomingInvite(nonce: "nonce-again", groupId: Self.g1))
    let joinedAgain = await invitee.repository.acceptIncomingInvite(
      inviteId: again.id, ourDisplayName: "Erin")
    #expect(joinedAgain.value == Self.g1)
    let answer = try #require(invitee.repositoryPacks.first).message
    try await inviter.handle(answer)

    // Then Bob takes us in, and his roster opens the same chat again
    #expect(try await status(invitee) == ConversationStatus.active.rawValue)
    let roster = try #require(inviter.navia.packs.first { $0.to == Self.erinAgain })
    let type = try packedJSON(roster.message).optString("type")
    #expect(type == DIDCommType.groupMembers.rawValue)
    try await invitee.handle(roster.message)
    let carol = try await invitee.members.getMember(groupId: Self.g1, groupDid: Self.carol)
    #expect(carol != nil)
  }

  @Test("a refusal waits while offline, goes out once, and the same accept again sends nothing")
  func refusalGoesOutOnce() async throws {
    try await group(inviter, own: Self.bob, creator: Self.carol, others: Self.full(with: []))
    try await invite(inviter, from: Self.bob)
    inviter.webSocket.connected = false

    try await inviter.handle(accept(from: Self.erin))
    #expect(inviter.navia.packs.isEmpty)
    inviter.webSocket.connected = true
    try await inviter.sweep()
    try await inviter.handle(accept(from: Self.erin))
    try await inviter.sweep()

    try #require(inviter.navia.packs.map(\.to) == [Self.erin])
    #expect(try type(of: inviter.navia.packs[0].message) == DIDCommType.groupRefused.rawValue)
  }

  @Test(
    "taking the contact in drops the refusal still queued to them",
    arguments: [false, true])
  func takenInAfterARefusal(creator: Bool) async throws {
    let admin = creator ? Self.bob : Self.carol
    try await group(
      inviter, own: Self.bob, creator: admin,
      others: Self.full(with: creator ? [] : [Self.carol]))
    try await invite(inviter, from: Self.bob)
    inviter.webSocket.connected = false
    try await inviter.handle(accept(from: Self.erin))

    // A member leaves, and Erin's accept of a second invite goes through
    try await inviter.handle(
      groupFrame(
        .groupLeave, id: "leave-member", from: "did:key:zMember1",
        body: jsonObject(["group_id": Self.g1])))
    try await invite(inviter, from: Self.bob, nonce: "nonce-again")
    try await inviter.handle(accept(from: Self.erin, nonce: "nonce-again"))
    inviter.webSocket.connected = true
    try await inviter.sweep()

    let toErin = try inviter.navia.packs.filter { $0.to == Self.erin }
      .map { try type(of: $0.message) }
    #expect(toErin.contains(DIDCommType.groupMembers.rawValue))
    #expect(!toErin.contains(DIDCommType.groupRefused.rawValue))
    #expect(!toErin.contains(DIDCommType.groupRemove.rawValue))
    #expect(try await inviter.leaveOutbox.getQueued(groupId: Self.g1).isEmpty)
    #expect(try await inviter.removeOutbox.getQueued(groupId: Self.g1).isEmpty)
  }

  @Test("two refused accepts are answered in a frame each, neither naming the other")
  func aFrameEach() async throws {
    try await group(inviter, own: Self.bob, creator: Self.carol, others: Self.full(with: []))
    try await invite(inviter, from: Self.bob)
    try await invite(
      inviter, from: Self.bob, nonce: "nonce-fred", pairwise: "did:key:zFredPairwise00000000")
    inviter.webSocket.connected = false
    try await inviter.handle(accept(from: Self.erin))
    try await inviter.handle(accept(from: Self.fred, nonce: "nonce-fred"))

    inviter.webSocket.connected = true
    try await inviter.sweep()

    let named = try inviter.navia.packs.map {
      texts(try packedJSON($0.message).optJSONArray("to"))
    }
    #expect(named.count == 2)
    #expect(Set(named) == [[Self.erin], [Self.fred]])
  }

  @Test("an accept that carries no nonce of ours is answered with nothing")
  func strangerGetsNothing() async throws {
    // A full group, so that an accept of ours would be refused
    try await group(inviter, own: Self.bob, creator: Self.carol, others: Self.full(with: []))
    try await invite(inviter, from: Self.bob)

    try await inviter.handle(accept(from: Self.fred, nonce: "nonce-guessed"))

    #expect(inviter.navia.packs.isEmpty)
  }

  @Test(
    "a refusal still queued when we are out of the group never names the others",
    arguments: [false, true])
  func queuedRefusalNamesNobody(removed: Bool) async throws {
    // Dave joined through us, so he is owed our leave either way
    try await group(
      inviter, own: Self.bob, creator: Self.carol, others: Self.full(with: [Self.carol]))
    try await inviter.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.dave, displayName: "Dave", addedAt: 2_000,
        addedByDid: Self.bob))
    try await invite(inviter, from: Self.bob)
    inviter.webSocket.connected = false
    try await inviter.handle(accept(from: Self.erin))

    if removed {
      try await inviter.handle(
        groupFrame(
          .groupRemove, id: "remove-bob", from: Self.carol, to: [Self.bob],
          body: jsonObject(["group_id": Self.g1, "did": Self.bob])))
    } else {
      _ = try groupSuccess(
        await inviter.repository.leaveGroup(
          groupId: Self.g1, eraseMine: false, heard: nil, successor: nil))
    }
    inviter.webSocket.connected = true
    try await inviter.sweep()

    let named = try inviter.navia.packs.flatMap {
      texts(try packedJSON($0.message).optJSONArray("to"))
    }
    #expect(named.contains(Self.dave))
    #expect(!named.contains(Self.erin))
  }

  @Test("a refusal queued from the DID a moving group leaves behind never names the members")
  func movingGroupNamesNobody() async throws {
    let moving = try GroupHarness(groupMoves: {
      MovingGroup(dids: [Self.bobBefore, Self.bob])
    })
    try await group(
      moving, own: Self.bob, creator: Self.carol, others: Self.full(with: [Self.carol]))
    // The invite went out before the move, from the old DID
    try await invite(moving, from: Self.bobBefore)
    moving.webSocket.connected = false
    try await moving.handle(accept(from: Self.erin))

    _ = try groupSuccess(
      await moving.repository.leaveGroup(
        groupId: Self.g1, eraseMine: false, heard: nil, successor: nil))
    moving.webSocket.connected = true
    try await moving.sweep()

    let named = try moving.navia.packs.flatMap {
      texts(try packedJSON($0.message).optJSONArray("to"))
    }
    #expect(named.contains(Self.carol))
    #expect(!named.contains(Self.erin))
  }

  @Test(
    "an accept that arrives after our membership ended gets a leave that names nobody else",
    arguments: [false, true])
  func lateAcceptNamesNobody(removed: Bool) async throws {
    // An invite still out, and two members who joined through us, whose leaves wait for the
    // connection
    try await group(inviter, own: Self.bob, creator: Self.carol, others: [Self.carol])
    for did in [Self.fred, Self.gina] {
      try await inviter.members.insertMember(
        GroupMemberRecord(
          groupId: Self.g1, groupDid: did, displayName: "M", addedAt: 2_000, addedByDid: Self.bob))
    }
    try await invite(inviter, from: Self.bob)
    inviter.webSocket.connected = false
    if removed {
      try await inviter.handle(
        groupFrame(
          .groupRemove, id: "remove-bob", from: Self.carol, to: [Self.bob],
          body: jsonObject(["group_id": Self.g1, "did": Self.bob])))
    } else {
      _ = try groupSuccess(
        await inviter.repository.leaveGroup(
          groupId: Self.g1, eraseMine: false, heard: nil, successor: nil))
    }
    // The accept comes later than the end: by the clock too
    inviter.clock.advance(by: .seconds(1))

    try await inviter.handle(accept(from: Self.erin))
    inviter.webSocket.connected = true
    try await inviter.sweep()

    let named = try inviter.navia.packs.map {
      (to: $0.to, named: texts(try packedJSON($0.message).optJSONArray("to")))
    }
    #expect(named.filter { $0.to == Self.erin }.map(\.named) == [[Self.erin]])
    let erinType = try inviter.navia.packs.filter { $0.to == Self.erin }
      .map { try type(of: $0.message) }
    #expect(erinType == [DIDCommType.groupLeave.rawValue])
    let toFred = try #require(named.first { $0.to == Self.fred }).named
    #expect(toFred.contains(Self.gina))
    #expect(!toFred.contains(Self.erin))
  }

  // MARK: The accepter

  @Test("the inviter leaving keeps a group whose creator left before we joined")
  func inviterLeaves() async throws {
    // The invite named Carol as the creator, who had left: no roster carries her row
    try await joined(invitee, inviter: Self.bob, creator: Self.carol)

    try await invitee.handle(
      groupFrame(
        .groupLeave, id: "leave-bob", from: Self.bob, body: jsonObject(["group_id": Self.g1])))

    #expect(try await status(invitee) == ConversationStatus.active.rawValue)
    let bob = try await invitee.members.getMember(groupId: Self.g1, groupDid: Self.bob)
    #expect(bob?.leftReason == "LEFT")
    let messages = try #require(
      try await first(invitee.messages.getMessagesForConversation(Self.g1)))
    let lines = messages.compactMap { SystemLineCodec.decode($0.content) }
    #expect(lines.count == 1)
  }

  @Test("group-refused from who invited us closes the group no roster ever came for")
  func refusedCloses() async throws {
    try await joined(invitee, inviter: Self.bob, creator: Self.carol)

    try await invitee.handle(refused(from: Self.bob))

    #expect(try await status(invitee) == ConversationStatus.closed.rawValue)
    #expect(invitee.advertiser.advertisedLater == [Self.erin])

    // The same frame again, and one for a group we do not know, do nothing
    try await invitee.handle(refused(from: Self.bob))
    try await invitee.handle(refused(from: Self.bob, group: "group-uuid-unknown"))
    #expect(invitee.advertiser.advertisedLater == [Self.erin])
    #expect(invitee.navia.packs.isEmpty)
  }

  struct Kept: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var creator: String? = carol
    var alsoKnown: String?
    var alsoLeft = false
    var sender: String = bob
  }

  @Test(
    "group-refused changes nothing from anybody else or once another is known",
    arguments: [
      Kept(testDescription: "from somebody else", sender: fred),
      Kept(testDescription: "from another member", alsoKnown: fred, sender: fred),
      Kept(testDescription: "the inviter created the group", creator: bob),
      Kept(testDescription: "the invite named no creator", creator: nil),
      Kept(testDescription: "a roster named the creator", alsoKnown: carol),
      Kept(testDescription: "we heard of the creator, who left", alsoKnown: carol, alsoLeft: true),
      Kept(testDescription: "we know another member", alsoKnown: fred),
    ])
  func refusedChangesNothing(known: Kept) async throws {
    try await joined(invitee, inviter: Self.bob, creator: known.creator)
    if let other = known.alsoKnown {
      try await invitee.members.insertMember(
        GroupMemberRecord(
          groupId: Self.g1, groupDid: other, displayName: "M", addedAt: 1_000,
          leftAt: known.alsoLeft ? 5_000 : nil, leftReason: known.alsoLeft ? "LEFT" : nil))
    }
    let rows = try await allRows(invitee)

    try await invitee.handle(refused(from: known.sender))

    #expect(try await status(invitee) == ConversationStatus.active.rawValue)
    #expect(try await allRows(invitee) == rows)
    #expect(invitee.advertiser.advertisedLater.isEmpty)
  }

  struct Ended: Sendable, CustomTestStringConvertible {
    let reasons: [GroupMemberLeftReason]
    var readsRemoved = true
    var onlyCreatorInvites = false

    var testDescription: String { reasons.map(\.rawValue).joined(separator: ", ") }
  }

  @Test(
    "a refusal reads as a removal, bars nobody from inviting again and hides no removal",
    arguments: [
      Ended(reasons: [.notTakenIn]),
      Ended(reasons: [.removed, .notTakenIn], onlyCreatorInvites: true),
      Ended(reasons: [.notTakenIn, .removed], onlyCreatorInvites: true),
      Ended(reasons: [.removed, .left, .notTakenIn]),
      Ended(reasons: [.removed, .left], readsRemoved: false),
    ])
  func refusalAmongOtherEnds(ended: Ended) async throws {
    for (index, reason) in ended.reasons.enumerated() {
      try await invitee.endedMemberships.record(
        EndedGroupMembershipRecord(
          ourGroupDid: "did:key:zEnded\(index)", groupId: Self.g1, reason: reason.rawValue,
          endedAt: Int64(index)))
    }

    var removedFrom = invitee.repository.getGroupsWeWereRemovedFrom().makeAsyncIterator()
    let listed = try await removedFrom.next()
    #expect(listed == (ended.readsRemoved ? [Self.g1] : []))
    let barred = try await invitee.endedMemberships.wereWeRemovedFrom(groupId: Self.g1)
    #expect(barred == ended.onlyCreatorInvites)
  }

  // MARK: Helpers

  /// The other members of a full group, `known` among them.
  private static func full(with known: [String]) -> [String] {
    let rest = AppConstants.Group.maxMembers - 1 - known.count
    return known + (0..<rest).map { "did:key:zMember\($0)" }
  }

  private func group(
    _ harness: GroupHarness, own: String, creator: String, others: [String]
  ) async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: own, displayName: "Me", isSelf: true, addedAt: 1_000,
        adminDid: creator))
    for did in others {
      try await harness.members.insertMember(
        GroupMemberRecord(groupId: Self.g1, groupDid: did, displayName: "M", addedAt: 1_000))
    }
    try await conversation(harness, own: own, other: others.first ?? own)
  }

  /// What Erin's accept of an invite of `inviter`'s writes, before any roster.
  private func joined(_ harness: GroupHarness, inviter: String, creator: String?) async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.erin, displayName: "Erin", isSelf: true, addedAt: 1_000,
        addedByDid: inviter, adminDid: creator))
    try await harness.members.insertMember(
      GroupMemberRecord(groupId: Self.g1, groupDid: inviter, displayName: "M", addedAt: 1_000))
    try await conversation(harness, own: Self.erin, other: inviter)
  }

  private func conversation(_ harness: GroupHarness, own: String, other: String) async throws {
    try await harness.conversations.insertConversation(
      conversationRecord(
        id: Self.g1, type: .group, name: "Projekat",
        participants: [
          participant(own, "Me", isCurrentUser: true),
          participant(other, "M", isCurrentUser: false),
        ]))
  }

  private func invite(
    _ harness: GroupHarness, from: String, nonce: String = nonce,
    pairwise: String = erinPairwise, status: String = "PENDING", accepter: String? = nil
  ) async throws {
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-\(nonce)", groupId: Self.g1, inviteePairwiseDid: pairwise,
        inviterGroupDid: from, nonce: nonce, contactName: "Erin", createdAt: 4_000, status: status,
        accepterGroupDid: accepter))
  }

  /// The contact Erin's invite goes to joined once, and the creator removed them.
  private func removedContact(_ harness: GroupHarness) async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.erinBefore, displayName: "Erin", addedAt: 1_000,
        leftAt: 5_000, leftReason: "REMOVED"))
    try await invite(
      harness, from: Self.bob, nonce: "nonce-before", status: "ACCEPTED", accepter: Self.erinBefore)
  }

  private func accept(from: String, nonce: String = nonce) -> String {
    groupFrame(
      .groupInviteAccept, id: "accept-\(from)", from: from,
      body: jsonObject(["group_id": Self.g1, "nonce": nonce, "name": "Erin"]))
  }

  private func refused(from: String, group: String = g1) -> String {
    groupFrame(
      .groupRefused, id: "refused-\(from)", from: from, body: jsonObject(["group_id": group]))
  }

  private func type(of message: String) throws -> String {
    try packedJSON(message).optString("type")
  }

  private func allRows(_ harness: GroupHarness) async throws -> Set<GroupMemberRecord> {
    Set(try await harness.members.getAllRowsForGroup(groupId: Self.g1))
  }

  private func status(_ harness: GroupHarness) async throws -> String? {
    try await harness.conversations.getConversationById(Self.g1)?.status
  }
}

/// A group of ours that is moving: the leave to each member goes from both of `dids`, the old one
/// and the new one.
private struct MovingGroup: GroupMoveLeave {
  let dids: [String]

  func ownMoveEnds(groupId: String) async -> [String] { dids }
  func beforeLeave(groupId: String) async {}
  func leaveRoutes(groupId: String, ourDid: String, recipients: [String]) async
    -> [String: [GroupLeaveRoute]]
  {
    let routes = dids.map { GroupLeaveRoute(did: $0) }
    return Dictionary(uniqueKeysWithValues: recipients.map { ($0, routes) })
  }
}
