import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// That a cancelled caller of `GroupRepositoryImpl` gets the cancellation back, not a failure it
/// would act on. Ported from nyx-android's `GroupRepositoryImplCancellationTest`.
///
/// The inbound group handler awaits storeIncomingInvite, markInviteAccepted and
/// broadcastMemberList inside the ordered pipeline; the reconnect sweep awaits resendPendingRoster;
/// sendGroupInvite and rejectIncomingInvite run on a screen's task. In each case the caller's task
/// decides what a cancellation means. Android rethrows the `CancellationException` its first DAO
/// call throws; the protocol's members answer an `AppResult` here, so a caller cancelled before the
/// call gets a failure whose cause is the `CancellationError`, and nothing is written or sent.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplCancellationTests {
  static let groupID = "group-uuid-1"
  static let inviteRowID = "invite-row-1"
  static let nonce = "nonce-bb1"
  static let inviterGroupDID = "did:key:zInviterGroupDid00000"
  static let inviterPairwiseDID = "did:key:zInviterPairwise00000"
  static let ourPairwiseDID = "did:key:zOurPairwise0000000000"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let contactDID = "did:key:zContact0000000000"

  let harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
  }

  // MARK: - Inbound handler path

  @Test("should rethrow cancellation while storing an incoming invite")
  func cancelledWhileStoringAnInvite() async throws {
    // Given an invite over a chat we have, which an uncancelled call would store
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-1", ourDid: Self.ourPairwiseDID, peerDid: Self.inviterPairwiseDID, peerName: "Bob"))
    let repository = harness.repository

    // When / Then
    let result = await inCancelledTask { await repository.storeIncomingInvite(Self.incomingInvite) }
    #expect(isCancelled(result))
    #expect(
      try await harness.invites.findIncomingInvite(nonce: Self.nonce, groupId: Self.groupID) == nil)
  }

  @Test("should rethrow cancellation while marking an invite accepted")
  func cancelledWhileMarkingAnInviteAccepted() async throws {
    // Given a PENDING invite of ours that an uncancelled call would settle
    try await givenOurGroup()
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-1", groupId: Self.groupID, inviteePairwiseDid: Self.contactDID,
        inviterGroupDid: Self.ourGroupDID, nonce: Self.nonce, contactName: "Bob", createdAt: 1_000,
        status: "PENDING"))
    let repository = harness.repository

    // When / Then
    let result = await inCancelledTask {
      await repository.markInviteAccepted(
        nonce: Self.nonce, accepterGroupDid: "did:key:zAccepter000000000", accepterName: "Bob",
        accepterPairwiseDid: nil)
    }
    #expect(isCancelled(result))
    #expect(try await harness.invites.findInviteByNonce(Self.nonce)?.status == "PENDING")
    #expect(try await harness.memberDids(Self.groupID) == [Self.ourGroupDID, Self.bobGroupDID])
  }

  @Test("should rethrow cancellation while broadcasting the member list")
  func cancelledWhileBroadcastingTheRoster() async throws {
    // Given a roster still owed to Bob
    try await givenOurGroup()
    try await harness.rosterOutbox.enqueue([
      GroupRosterOutboxRecord(groupId: Self.groupID, recipientDid: Self.bobGroupDID, queuedAt: 1)
    ])
    let repository = harness.repository

    // When / Then
    let result = await inCancelledTask {
      await repository.broadcastMemberList(groupId: Self.groupID)
    }
    #expect(isCancelled(result))
    #expect(harness.navia.packs.isEmpty)
    #expect(
      try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID) == [
        Self.bobGroupDID
      ])
  }

  // MARK: - Reconnect sweep path

  @Test("should rethrow cancellation while replaying the roster outbox")
  func cancelledWhileReplayingTheRoster() async throws {
    // Given the connection flaps and the sweep is cancelled, with a roster still owed
    try await givenOurGroup()
    try await harness.rosterOutbox.enqueue([
      GroupRosterOutboxRecord(groupId: Self.groupID, recipientDid: Self.bobGroupDID, queuedAt: 1)
    ])
    let repository = harness.repository

    // When / Then the sweep sees a cancellation, not a failed replay it would charge budget for
    let result = await inCancelledTask {
      await repository.resendPendingRoster(groupId: Self.groupID)
    }
    #expect(isCancelled(result))
    #expect(harness.sentMessages.isEmpty)
    #expect(
      try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID) == [
        Self.bobGroupDID
      ])
  }

  // MARK: - UI path

  @Test("should rethrow cancellation while sending a group invite")
  func cancelledWhileSendingAnInvite() async throws {
    // Given a group of ours and a chat with the contact
    try await givenOurGroup()
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-1", ourDid: Self.ourPairwiseDID, peerDid: Self.contactDID, peerName: "Bob"))
    let repository = harness.repository

    // When / Then
    let result = await inCancelledTask {
      await repository.sendGroupInvite(
        groupId: Self.groupID, contactPairwiseDid: Self.contactDID, contactName: "Bob")
    }
    #expect(isCancelled(result))
    #expect(try await harness.invites.getAllInvitesForGroup(groupId: Self.groupID).isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should rethrow cancellation while rejecting an incoming invite")
  func cancelledWhileRejectingAnInvite() async throws {
    // Given
    try await harness.invites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: Self.inviteRowID, groupId: Self.groupID, inviterGroupDid: Self.inviterGroupDID,
        inviterPairwiseDid: Self.inviterPairwiseDID, inviterName: "Bob", groupName: "Projekat",
        nonce: Self.nonce, receivedAt: 1_000, status: "PENDING", rk: testInviterRk))
    let repository = harness.repository

    // When / Then
    let result = await inCancelledTask {
      await repository.rejectIncomingInvite(inviteId: Self.inviteRowID)
    }
    #expect(isCancelled(result))
    #expect(try await harness.invites.getIncomingInviteById(Self.inviteRowID)?.status == "PENDING")
  }

  @Test("should still report an ordinary failure as a failed result")
  func ordinaryFailureIsAFailedResult() async throws {
    // Given the database cannot be read
    try harness.database.close()

    // When
    let result = await harness.repository.storeIncomingInvite(Self.incomingInvite)

    // Then
    _ = try groupFailure(result)
    #expect(!isCancelled(result))
  }

  // MARK: - Helpers

  static let incomingInvite = IncomingGroupInvite(
    groupId: groupID, inviterGroupDid: inviterGroupDID, inviterPairwiseDid: inviterPairwiseDID,
    inviterName: "Bob", nonce: nonce, receivedAt: 1_000, groupName: "Projekat",
    bundle: testInviterBundle)

  /// Our self row and Bob's in an ACTIVE group conversation.
  private func givenOurGroup() async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.groupID, groupDid: Self.ourGroupDID, displayName: "Alice", isSelf: true,
        addedAt: 1_000, adminDid: Self.ourGroupDID))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.groupID, groupDid: Self.bobGroupDID, displayName: "Bob", addedAt: 1_000))
    try await harness.conversations.insertConversation(
      conversationRecord(
        id: Self.groupID, type: .group, name: "Projekat",
        participants: [
          participant(Self.ourGroupDID, "Alice", isCurrentUser: true),
          participant(Self.bobGroupDID, "Bob", isCurrentUser: false),
        ]))
  }
}
