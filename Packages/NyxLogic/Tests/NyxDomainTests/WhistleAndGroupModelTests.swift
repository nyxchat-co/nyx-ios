import Testing

@testable import NyxDomain

/// The whistle and group models: the fan-out result and the descriptions that keep DIDs, names
/// and nonces out of logs. The close reasons are NyxProtocol's (`WhistleBodiesTests`).
struct WhistleAndGroupModelTests {
  @Test("should be complete once nobody is left queued")
  func fanOut() {
    #expect(GroupFanOutResult(sent: 3, queued: 0).isComplete)
    #expect(GroupFanOutResult(sent: 0, queued: 0).isComplete)
    #expect(!GroupFanOutResult(sent: 2, queued: 1).isComplete)
  }

  @Test("should describe an incoming invite by its time only")
  func incomingInviteDescription() {
    let invite = IncomingGroupInvite(
      groupId: "g-1", inviterGroupDid: "did:peer:group", inviterPairwiseDid: "did:peer:pair",
      inviterName: "Alice", nonce: "n-1", receivedAt: 1_234, adminDid: "did:peer:admin")

    #expect("\(invite)" == "IncomingGroupInvite(receivedAt=1234)")
    #expect(String(reflecting: invite) == "IncomingGroupInvite(receivedAt=1234)")
    #expect(invite.id == "" && invite.groupName == "" && invite.inviteePairwiseDid == nil)
  }

  @Test("should describe a member by isAdmin only")
  func memberDescription() {
    #expect("\(GroupMember(name: "Alice", groupDid: "did:peer:a"))" == "GroupMember(isAdmin=false)")
    #expect(
      String(reflecting: GroupMember(name: "Alice", groupDid: "did:peer:a", isAdmin: true))
        == "GroupMember(isAdmin=true)")
  }

  @Test("should describe an invite standing by its counts only")
  func standingDescription() {
    let standing = GroupInviteStanding(
      memberPairwiseDids: ["did:a", "did:b"], invitedPairwiseDids: ["did:c"])

    #expect("\(standing)" == "GroupInviteStanding(members=2, invited=1, removed=0)")
    #expect(String(reflecting: standing) == "GroupInviteStanding(members=2, invited=1, removed=0)")
    #expect(
      GroupInviteStanding()
        == GroupInviteStanding(
          memberPairwiseDids: [], invitedPairwiseDids: [], removedPairwiseDids: []))
  }

  @Test("should describe an unpacked message by its type name only")
  func unpackedDescription() {
    let message = UnpackedMessage(
      id: "m-1", msgType: "https://didcomm.org/basicmessage/2.0/message", body: "secret",
      from: "did:peer:a", to: ["did:peer:b"], createdTime: 1_700_000_000,
      expiresTime: 1_700_086_400)

    #expect("\(message)" == "UnpackedMessage")
    #expect(String(reflecting: message) == "UnpackedMessage")
  }
}
