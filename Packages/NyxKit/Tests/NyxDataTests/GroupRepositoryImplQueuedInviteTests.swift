import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// A round of invites is stored whole before the first leaves: each turn can take a while at
/// Maximum, and an app that is closed part way through sends the rest when it starts again.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplQueuedInviteTests {
  static let g1 = "group-uuid-1"
  static let david = "did:key:zDavidPairwise00000000"
  static let erin = "did:key:zErinPairwise000000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"

  private let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    let contacts = [
      ("direct-david", Self.david, "David"), ("direct-erin", Self.erin, "Erin"),
    ]
    for (id, peer, name) in contacts {
      try await harness.conversations.insertConversation(
        directConversation(
          id, ourDid: "did:key:zOurDidWith\(name)", peerDid: peer, peerName: name,
          ourName: "Carol"))
    }
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.ourG1Did, displayName: "Carol", isSelf: true,
        addedAt: 1_000, adminDid: Self.ourG1Did))
  }

  private var sent: Int {
    harness.webSocket.calls.filter { if case .sendRouted = $0 { true } else { false } }.count
  }

  private func statuses() async throws -> [String: String] {
    let rows = try await harness.invites.getAllInvitesForGroup(groupId: Self.g1)
    return Dictionary(uniqueKeysWithValues: rows.map { ($0.inviteePairwiseDid, $0.status) })
  }

  private func queueBoth() async {
    await harness.repository.queueGroupInvites(
      groupId: Self.g1,
      invites: [
        (contactPairwiseDid: Self.david, contactName: "David"),
        (contactPairwiseDid: Self.erin, contactName: "Erin"),
      ])
  }

  @Test("an app ended between two invites of a round sends the second when it starts again")
  func restSentAtTheNextStart() async throws {
    await queueBoth()
    #expect(try await statuses() == [Self.david: "QUEUED", Self.erin: "QUEUED"])
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g1).invitedPairwiseDids
        == [Self.david, Self.erin])

    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.david, contactName: "David"))
    // The process ends here: nothing but the database is left of the round
    #expect(try await statuses() == [Self.david: "PENDING", Self.erin: "QUEUED"])

    try await harness.sweep()

    #expect(sent == 2)
    #expect(try await statuses() == [Self.david: "PENDING", Self.erin: "PENDING"])
    try await harness.sweep()
    #expect(sent == 2)
  }

  @Test("a queued invite goes on waiting while there is no connection, and a leave cancels it")
  func waitsForAConnection() async throws {
    await queueBoth()
    harness.webSocket.connected = false

    try await harness.sweep()
    #expect(sent == 0)
    #expect(try await statuses() == [Self.david: "QUEUED", Self.erin: "QUEUED"])

    try await harness.invites.cancelPendingInvitesForGroup(groupId: Self.g1)
    harness.webSocket.connected = true
    try await harness.sweep()

    #expect(sent == 0)
    #expect(try await statuses() == [Self.david: "CANCELLED", Self.erin: "CANCELLED"])
  }
}
