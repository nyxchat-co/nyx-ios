import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A mailbox link that is closed until someone waits for it, as an idle one is: a send before the
/// wait answers `notConnected`, as the real link does.
private final class IdleMailboxLink: WhistleWire {
  private struct State {
    var up = false
    var sent: [String] = []
  }

  let mailbox: String
  private let state = OSAllocatedUnfairLock(initialState: State())
  var sentTo: [String] { state.withLock { $0.sent } }

  init(mailbox: String) { self.mailbox = mailbox }

  func carries(_ did: String) async throws -> Bool { did == mailbox }
  func isUp(_ whistleDid: String) -> Bool { state.withLock { $0.up } }
  func awaitUp(_ whistleDid: String, timeout: Duration) async -> Bool {
    state.withLock { $0.up = whistleDid == mailbox }
    return isUp(whistleDid)
  }
  func wake(_ whistleDid: String) {}
  func send(whistleDid: String, to: String, envelope: String, openNavia: Bool) async throws
    -> AckResult
  {
    state.withLock { state in
      guard state.up else { return .notConnected }
      state.sent.append(to)
      return .acked
    }
  }
  func sendUnconfirmed(whistleDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> Bool
  { false }
  func holdFor(_ whistleDid: String, duration: Duration) {}
  func wakeAfter(_ whistleDid: String, delay: Duration) {}
  func retire(_ whistleDid: String) {}
}

/// An invite from a chat that moved to a mailbox (`docs/protocols/mailboxes.md`) leaves on that
/// mailbox's own link, which closes while idle: the invite waits for it rather than failing.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplMailboxInviteTests {
  static let g1 = "group-uuid-1"
  static let ourMailboxDid = "did:key:zOurMailbox0000000000"
  static let davidPairwiseDid = "did:key:zDavidPairwise00000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"

  @Test("an invite from a mailbox chat brings the idle link up and goes on it, not the main socket")
  func inviteWaitsForTheMailboxLink() async throws {
    let link = IdleMailboxLink(mailbox: Self.ourMailboxDid)
    let harness = try GroupHarness(mailboxWire: link)
    harness.navia.mint(Self.ourG1Did)
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-david", ourDid: Self.ourMailboxDid, peerDid: Self.davidPairwiseDid,
        peerName: "David", ourName: "Carol"))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.ourG1Did, displayName: "Carol", isSelf: true,
        addedAt: 1_000, adminDid: Self.ourG1Did))

    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    #expect(link.sentTo == [Self.davidPairwiseDid])
    let onMain = harness.webSocket.calls.filter {
      if case .sendRouted = $0 { true } else { false }
    }
    #expect(onMain.isEmpty, "nothing of the mailbox chat went on the main socket")
  }
}
