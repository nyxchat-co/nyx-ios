import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// A pending group invite going out again: the same nonce and row, once a minute at most.
/// We are Carol, who created G1.
@Suite(.timeLimit(.minutes(2)))
struct GroupRepositoryImplResendTests {
  static let g1 = "group-uuid-1"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let davidPairwiseDid = "did:key:zDavidPairwise00000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.ourG1Did)
    harness.navia.answerPacks { _ in "packed-control" }
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-david", ourDid: Self.ourPairwiseDid, peerDid: Self.davidPairwiseDid,
        peerName: "David", ourName: "Carol"))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.ourG1Did, displayName: "Carol", isSelf: true,
        addedAt: 1_000, adminDid: Self.ourG1Did))
  }

  @Test("should send a pending invite again with its own nonce and row, once a minute at most")
  func resendsTheSameInvite() async throws {
    let first = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    let again = await harness.repository.sendGroupInvite(
      groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David")
    let tooSoon = await harness.repository.sendGroupInvite(
      groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David")

    #expect(try groupSuccess(again).nonce == first.nonce)
    #expect(try groupFailure(tooSoon).message == GroupFailure.resendTooSoon.message)
    #expect(try await harness.invites.getAllInvitesForGroup(groupId: Self.g1).count == 1)
    #expect(harness.repositoryPacks.count == 2)
  }

  @Test("an invite from a linked device marks the DID that device answers on, not the root's")
  func linkedDeviceMarksItsOwnDid() async throws {
    let deviceDid = "did:key:zOurLinkedG1000000000"
    try await harness.testDatabase.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.ourG1Did, deviceDid: deviceDid, ik: Data(count: 32), thisDevice: true))

    let mailboxes = MailboxRepositoryImpl(
      store: MailboxStore(database: harness.testDatabase.database),
      conversationStore: harness.testDatabase.conversations,
      groupMemberStore: harness.testDatabase.groupMembers, devices: harness.testDatabase.devices,
      messages: { fatalError("not used") })
    harness.funding.place(by: { try await mailboxes.socket(ofMarkOn: $0) })

    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    #expect(harness.funding.asked == [[PayMark(did: deviceDid, kind: .in)]])
  }

  @Test("an invite from a linked device with no DID of its own in the group marks nothing")
  func linkedDeviceMarksNoRoot() async throws {
    try await harness.testDatabase.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:2.l1",
        linkPeerDid: "did:peer:2.l2"))

    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    #expect(harness.funding.asked.isEmpty)
  }

  @Test("should neither resend to a contact who is a member by now nor pack a bundle for them")
  func memberGetsNoResend() async throws {
    // Given David's invite waits, and his accept of Bob's invite to us tied him to a member
    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))
    let packsBefore = harness.repositoryPacks.count
    try await harness.invites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: "in-1", groupId: Self.g1, inviterGroupDid: "did:key:zDavidGroupDidG1000000",
        inviterPairwiseDid: Self.davidPairwiseDid, inviterName: "David", nonce: "nonce-in",
        receivedAt: 1_000, status: GroupInviteStatus.accepted.rawValue))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: "did:key:zDavidGroupDidG1000000", displayName: "David",
        addedAt: 1_000))

    // When we try to send it again
    let again = await harness.repository.sendGroupInvite(
      groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David")

    // Then nothing is packed
    #expect(try groupFailure(again).message == GroupFailure.alreadyMember.message)
    #expect(harness.repositoryPacks.count == packsBefore)
  }

  @Test("should let a resend through once the minute is over, per contact and group")
  func limiterWindow() {
    // time, group, contact, allowed
    let steps: [(Int, String, String, Bool)] = [
      (0, "g1", "bob", true), (30_000, "g1", "bob", false), (30_000, "g1", "carol", true),
      (30_000, "g2", "bob", true), (59_999, "g1", "bob", false), (60_000, "g1", "bob", true),
      (100_000, "g1", "bob", false),
    ]
    let limiter = GroupInviteResendLimiter()
    let start = ContinuousClock.now

    for (millis, group, contact, allowed) in steps {
      #expect(
        limiter.tryAcquire(
          groupId: group, contactPairwiseDid: contact, now: start + .milliseconds(millis))
          == allowed)
    }
    limiter.release(groupId: "g1", contactPairwiseDid: "bob")
    #expect(
      limiter.tryAcquire(
        groupId: "g1", contactPairwiseDid: "bob", now: start + .milliseconds(100_001)))
  }
}
