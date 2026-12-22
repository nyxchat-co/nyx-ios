import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// That `createGroup` and `acceptIncomingInvite` withdraw the group DID they minted and advertised
/// whenever they end before the group is stored (the join's transaction commits, for an accept),
/// and never once it is. iOS-only: Android leaves the DID registered with the mediator and unknown
/// on the device (parity.md, Group DID of a failed create or accept).
///
/// The withdrawal is the one a leave sends for its DID, `advertiseLater`: the closing advertise, in
/// a task of the writer's own. The fake advertiser records it as it is asked, so each case reads it
/// right after the call. The refusal inside the transaction is
/// `GroupRepositoryImplTwoGroupsTests`' `should refuse the accept in its transaction when a roster
/// claims the inviter's DID while ours is advertised`.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplUnstoredDidTests {
  static let groupID = "group-uuid-1"
  static let newGroupDID = "did:key:zNewGroupDid000000000"
  static let inviterGroupDID = "did:key:zInviterGroupDid00000"
  static let inviterPairwiseDID = "did:key:zInviterPairwise00000"
  static let inviteRowID = "invite-row-1"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.newGroupDID)
    try await harness.invites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: Self.inviteRowID, groupId: Self.groupID, inviterGroupDid: Self.inviterGroupDID,
        inviterPairwiseDid: Self.inviterPairwiseDID, inviterName: "Bob", groupName: "Projekat",
        nonce: "nonce-bb1", receivedAt: 1_000, status: "PENDING", rk: testInviterRk))
  }

  // MARK: - createGroup

  @Test("should keep the group DID registered once the group is created")
  func keepsTheDidOfACreatedGroup() async throws {
    // When
    let group = try groupSuccess(await harness.repository.createGroup(groupName: "Projekat"))

    // Then
    #expect(
      try await harness.members.getSelfMember(groupId: group.id)?.groupDid == Self.newGroupDID)
    #expect(try await harness.conversations.getConversationById(group.id) != nil)
    #expect(harness.advertiser.advertisedLater.isEmpty)
  }

  @Test("should withdraw the new group's DID when its advertise fails")
  func withdrawsTheNewGroupsDidWhenTheAdvertiseFails() async throws {
    // Given the mediator never ACKs the AUTH, which may still have reached it
    harness.advertiser.answer(.error(.networkError(message: "Timeout waiting for server ACK")))

    // When
    let result = await harness.repository.createGroup(groupName: "Projekat")

    // Then
    #expect(try groupFailure(result).message == "Timeout waiting for server ACK")
    try await expectNewGroupWithdrawn(memberRows: 0)
  }

  @Test("should withdraw the new group's DID when the create is cancelled during the advertise")
  func withdrawsTheNewGroupsDidWhenCancelledDuringTheAdvertise() async throws {
    // Given the caller is cancelled while the mediator ACKs the DID
    harness.advertiser.onAdvertise { _ in withUnsafeCurrentTask { $0?.cancel() } }

    // When the create runs in a task of its own, the one the hook cancels
    let repository = harness.repository
    let result = await Task { await repository.createGroup(groupName: "Projekat") }.value

    // Then the cancellation comes back as one, after the advertise it names
    #expect(isCancelled(result))
    #expect(harness.advertiser.advertises.map(\.did) == [Self.newGroupDID])
    try await expectNewGroupWithdrawn(memberRows: 0)
  }

  @Test("should withdraw the new group's DID when the profile read is cancelled")
  func withdrawsTheNewGroupsDidWhenTheProfileReadIsCancelled() async throws {
    // Given the read of our display name ends in a cancellation, the one error it hands on
    harness.users.stub { $0.getCurrentUser = { throw CancellationError() } }

    // When
    let result = await harness.repository.createGroup(groupName: "Projekat")

    // Then the DID was advertised, and is withdrawn
    #expect(isCancelled(result))
    #expect(harness.advertiser.advertises.map(\.did) == [Self.newGroupDID])
    try await expectNewGroupWithdrawn(memberRows: 0)
  }

  @Test("should withdraw the new group's DID when our member row cannot be stored")
  func withdrawsTheNewGroupsDidWhenTheMemberInsertFails() async throws {
    // Given every member insert fails
    try await harness.testDatabase.failWrites(
      "member", on: "group_members", event: "INSERT", message: "member insert failed")

    // When
    let result = await harness.repository.createGroup(groupName: "Projekat")

    // Then
    _ = try groupFailure(result)
    try await expectNewGroupWithdrawn(memberRows: 0)
  }

  @Test("should withdraw the new group's DID when its conversation cannot be stored")
  func withdrawsTheNewGroupsDidWhenTheConversationInsertFails() async throws {
    // Given every conversation insert fails, after our member row is stored
    try await harness.testDatabase.failWrites(
      "conversation", on: "conversations", event: "INSERT", message: "conversation insert failed")

    // When
    let result = await harness.repository.createGroup(groupName: "Projekat")

    // Then the member row is there, as on Android, which does not share one transaction between
    // the two inserts, but without its conversation the DID receives nothing, so it is withdrawn
    _ = try groupFailure(result)
    try await expectNewGroupWithdrawn(memberRows: 1)
  }

  // MARK: - acceptIncomingInvite

  @Test("should keep the group DID registered once the join has committed")
  func keepsTheDidOfACommittedJoin() async throws {
    // When
    let result = await accept()

    // Then
    #expect(try groupSuccess(result) == Self.groupID)
    #expect(
      try await harness.members.getSelfMember(groupId: Self.groupID)?.groupDid == Self.newGroupDID)
    #expect(harness.advertiser.advertisedLater.isEmpty)
  }

  @Test("should withdraw the group DID when its advertise fails")
  func withdrawsWhenTheAdvertiseFails() async throws {
    // Given the mediator never ACKs the AUTH, which may still have reached it
    harness.advertiser.answer(.error(.networkError(message: "Timeout waiting for server ACK")))

    // When
    let result = await accept()

    // Then
    #expect(try groupFailure(result).message == "Timeout waiting for server ACK")
    try await expectWithdrawnAndNothingStored()
  }

  @Test("should withdraw the group DID when the socket is not connected for the accept")
  func withdrawsWhenTheSocketIsNotConnected() async throws {
    // Given the connection drops while the mediator ACKs our DID
    let harness = harness
    harness.advertiser.onAdvertise { _ in harness.webSocket.connected = false }

    // When
    let result = await accept()

    // Then the accept never left, and the DID it would have come from is withdrawn
    #expect(try groupFailure(result).message == "WebSocket not connected")
    #expect(harness.advertiser.advertises.map(\.request) == [.opening(.chat)])
    #expect(harness.sentMessages.isEmpty)
    try await expectWithdrawnAndNothingStored()
  }

  @Test("should withdraw the group DID when the socket refuses the accept")
  func withdrawsWhenTheSocketRefusesTheAccept() async throws {
    // Given the socket throws as it takes the frame
    harness.webSocket.stub { $0.sendRouted = { _ in throw TestFailure("socket closed") } }

    // When
    let result = await accept()

    // Then
    _ = try groupFailure(result)
    #expect(harness.sentMessages == ["packed"])
    try await expectWithdrawnAndNothingStored()
  }

  @Test("should withdraw the group DID when the join's transaction fails")
  func withdrawsWhenTheTransactionFails() async throws {
    // Given the join's transaction fails as its block returns, after every write in it
    harness.transactions.failNextAtEnd()

    // When
    let result = await accept()

    // Then the accept went out, but nothing of the join is stored, so the DID is withdrawn
    _ = try groupFailure(result)
    #expect(harness.sentMessages == ["packed"])
    #expect(harness.transactions.opened == 1)
    try await expectWithdrawnAndNothingStored()
  }

  @Test("should withdraw the group DID when the accept is cancelled after the advertise")
  func withdrawsWhenCancelledAfterTheAdvertise() async throws {
    // Given the caller is cancelled while the mediator ACKs our DID
    harness.advertiser.onAdvertise { _ in withUnsafeCurrentTask { $0?.cancel() } }

    // When the accept runs in a task of its own, the one the hook cancels
    let repository = harness.repository
    let result = await Task {
      await repository.acceptIncomingInvite(inviteId: Self.inviteRowID, ourDisplayName: "Alice")
    }.value

    // Then the cancellation comes back as one, after the advertise it names, and the DID is
    // withdrawn all the same
    #expect(isCancelled(result))
    #expect(harness.advertiser.advertises.map(\.did) == [Self.newGroupDID])
    try await expectWithdrawnAndNothingStored()
  }

  // MARK: - Helpers

  private func accept() async -> AppResult<String> {
    await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")
  }

  /// The new group's DID was withdrawn once, the device holds `memberRows` rows for it and no
  /// group conversation.
  private func expectNewGroupWithdrawn(memberRows: Int) async throws {
    #expect(harness.advertiser.advertisedLater == [Self.newGroupDID])
    #expect(try await harness.members.findAllRowsByGroupDid(Self.newGroupDID).count == memberRows)
    #expect(try await harness.conversations.getConversationsByType("GROUP").isEmpty)
  }

  /// The DID was withdrawn once, the device holds nothing of the group, and the invite is still
  /// pending for another try.
  private func expectWithdrawnAndNothingStored() async throws {
    #expect(harness.advertiser.advertisedLater == [Self.newGroupDID])
    #expect(try await harness.members.getAllRowsForGroup(groupId: Self.groupID).isEmpty)
    #expect(try await harness.members.findAllRowsByGroupDid(Self.newGroupDID).isEmpty)
    #expect(try await harness.conversations.getConversationById(Self.groupID) == nil)
    #expect(
      try await harness.invites.getIncomingInviteById(Self.inviteRowID)?.status == "PENDING")
  }
}
