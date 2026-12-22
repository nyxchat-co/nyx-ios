import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// That `acceptIncomingInvite` starts the group's conversation with the timer the invite carried
/// (nyx-android's `createGroupConversation(timer = invite.timer)`), and with none when it carried
/// none.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplInviteTimerTests {
  static let groupID = "group-uuid-1"
  static let newGroupDID = "did:key:zNewGroupDid000000000"
  static let inviteRowID = "invite-row-1"

  let harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.newGroupDID)
  }

  private func insertInvite(timerSecs: Int?, timerRev: Int64?) async throws {
    try await harness.invites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: Self.inviteRowID, groupId: Self.groupID,
        inviterGroupDid: "did:key:zInviterGroupDid00000",
        inviterPairwiseDid: "did:key:zInviterPairwise00000", inviterName: "Bob",
        groupName: "Projekat", nonce: "nonce-bb1", receivedAt: 1_000, status: "PENDING",
        rk: testInviterRk, timerSecs: timerSecs, timerRev: timerRev))
  }

  @Test("should start the group's conversation with the timer of the invite")
  func startsWithTheInvitesTimer() async throws {
    try await insertInvite(timerSecs: 86_400, timerRev: 3)

    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    #expect(try groupSuccess(result) == Self.groupID)
    let conversation = try #require(
      try await harness.conversations.getConversationById(Self.groupID))
    #expect(conversation.disappearSecs == 86_400)
    #expect(conversation.disappearRev == 3)
  }

  @Test("should start the group's conversation with no timer when the invite carried none")
  func startsWithNoTimer() async throws {
    try await insertInvite(timerSecs: nil, timerRev: nil)

    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    #expect(try groupSuccess(result) == Self.groupID)
    let conversation = try #require(
      try await harness.conversations.getConversationById(Self.groupID))
    #expect(conversation.disappearSecs == 0)
    #expect(conversation.disappearRev == 0)
  }
}
