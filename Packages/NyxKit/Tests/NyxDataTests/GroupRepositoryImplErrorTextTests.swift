import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// A group invite or accept that Navia refuses to pack fails with an error that names the Navia
/// error's type only, and every refusal fails as a `GroupFailure` named for its reason: ported from
/// nyx-android's `GroupRepositoryImplErrorTextTest`. Navia's text can quote DIDs, and the caller
/// logs the failure it gets back, so neither the text nor the Navia error itself travels in the
/// failure. On Android the failure is the `GroupFailure` throwable; here it is the `AppError`
/// that carries it as its cause, which `errorTypeName(_:)` reads.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplErrorTextTests {
  static let g1 = "group-uuid-1"
  static let otherGroup = "group-uuid-other"
  static let strangerDid = "did:key:zStranger0000000000"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  static let davidPairwiseDid = "did:key:zDavidPairwise00000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"
  static let bobG1Did = "did:key:zBobGroupDidG10000000"
  static let naviaText = "Message encryption failed: askar found no key for \(davidPairwiseDid)"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.ourG1Did)
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-bob", ourDid: Self.ourPairwiseDid, peerDid: Self.bobPairwiseDid, peerName: "Bob"))
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-david", ourDid: Self.ourPairwiseDid, peerDid: Self.davidPairwiseDid,
        peerName: "David"))
  }

  @Test("a refused invite pack fails by the Navia error's type, with no text and no cause")
  func refusedInvitePack() async throws {
    // Given we are in G1, and Navia then refuses to pack the invite with text naming a DID
    try await joinG1ThroughBob()
    harness.clearCalls()
    refusePacks()

    // When
    let failure = try groupFailure(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    // Then
    #expect(failure.cause as? GroupFailure == .invitePackFailed(errorType: "CryptoError"))
    #expect(failure.message == "Failed to send invite: CryptoError")
    expectNoNaviaText(failure)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("a refused accept pack fails by the Navia error's type, with no text and no cause")
  func refusedAcceptPack() async throws {
    // Given Bob's invite to G1 is stored, and Navia refuses to pack our accept
    let inviteId = try await storeBobsInvite()
    refusePacks()

    // When
    let failure = try groupFailure(
      await harness.repository.acceptIncomingInvite(inviteId: inviteId, ourDisplayName: "Carol"))

    // Then
    #expect(failure.cause as? GroupFailure == .acceptPackFailed(errorType: "CryptoError"))
    #expect(failure.message == "Failed to send accept: CryptoError")
    expectNoNaviaText(failure)
  }

  @Test("an accept whose keys the engine refuses drops the invite instead of failing on every tap")
  func refusedInviteKeys() async throws {
    let inviteId = try await storeBobsInvite()
    harness.naviaRepository.stub {
      $0.startRatchetSession = { _, _, _ in
        .error(.validationError(message: "The ratchet bundle was refused"))
      }
    }

    let failure = try groupFailure(
      await harness.repository.acceptIncomingInvite(inviteId: inviteId, ourDisplayName: "Carol"))

    #expect(failure.cause as? GroupFailure == .inviteKeysRefused)
    #expect(try await harness.invites.getIncomingInviteById(inviteId)?.status == "REJECTED")
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
  }

  // The callers log a failure by its type only, so each refusal is a type named for its reason.

  @Test("an invite to a group we are not in fails as NotGroupMember")
  func inviteToAGroupWeAreNotIn() async throws {
    let failure = try groupFailure(
      await harness.repository.sendGroupInvite(
        groupId: Self.otherGroup, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    expectFailure(failure, "NotGroupMember")
  }

  @Test("an invite to a contact we have no chat with fails as NoDirectChat")
  func inviteToAContactWithNoChat() async throws {
    try await joinG1ThroughBob()

    let failure = try groupFailure(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.strangerDid, contactName: "Eve"))

    expectFailure(failure, "NoDirectChat")
  }

  @Test("an invite while the socket is down fails as SocketNotConnected")
  func inviteWhileTheSocketIsDown() async throws {
    try await joinG1ThroughBob()
    harness.webSocket.connected = false

    let failure = try groupFailure(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    expectFailure(failure, "SocketNotConnected")
  }

  @Test("an accept with no matching invite fails as InviteNotFound")
  func acceptWithNoInvite() async throws {
    let failure = try groupFailure(
      await harness.repository.markInviteAccepted(
        nonce: "nonce-unknown", accepterGroupDid: Self.bobG1Did, accepterName: "Bob",
        accepterPairwiseDid: Self.bobPairwiseDid))

    expectFailure(failure, "InviteNotFound")
  }

  @Test("a roster for a group we are not in fails as NotGroupMember")
  func rosterForAGroupWeAreNotIn() async throws {
    let failure = try groupFailure(
      await harness.repository.updateGroupMembers(
        groupId: Self.otherGroup, senderGroupDid: Self.bobG1Did,
        members: [GroupMember(name: "Bob", groupDid: Self.bobG1Did)]))

    expectFailure(failure, "NotGroupMember")
  }

  @Test("a roster from a sender who is not a member fails as SenderNotGroupMember")
  func rosterFromANonMember() async throws {
    try await joinG1ThroughBob()

    let failure = try groupFailure(
      await harness.repository.updateGroupMembers(
        groupId: Self.g1, senderGroupDid: Self.strangerDid,
        members: [GroupMember(name: "Eve", groupDid: Self.strangerDid)]))

    expectFailure(failure, "SenderNotGroupMember")
  }

  @Test("leaving a group that is not ours fails as NotActiveGroup")
  func leavingAGroupThatIsNotOurs() async throws {
    let failure = try groupFailure(await harness.repository.leaveGroup(groupId: Self.otherGroup))

    expectFailure(failure, "NotActiveGroup")
  }

  // MARK: Helpers

  /// A refusal reads as its reason by `errorTypeName(_:)`, whose text holds no DID.
  private func expectFailure(
    _ failure: AppError, _ name: String, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(errorTypeName(failure) == name, sourceLocation: sourceLocation)
    #expect((failure.cause as? GroupFailure)?.name == name, sourceLocation: sourceLocation)
    #expect(
      !failure.message.contains("did:"), "\(failure.message)", sourceLocation: sourceLocation)
  }

  /// Nothing of Navia's reaches the failure: not its text, in the message or the cause's.
  private func expectNoNaviaText(
    _ failure: AppError, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    for text in [failure.message, "\(String(describing: failure.cause))", "\(failure)"] {
      #expect(!text.contains("askar"), "\(text)", sourceLocation: sourceLocation)
      #expect(!text.contains("did:"), "\(text)", sourceLocation: sourceLocation)
    }
  }

  private func refusePacks() {
    harness.naviaRepository.stub {
      $0.packRouted = { _, _, _ in .error(.cryptoError(message: Self.naviaText)) }
    }
  }

  private func storeBobsInvite() async throws -> String {
    _ = try groupSuccess(
      await harness.repository.storeIncomingInvite(
        IncomingGroupInvite(
          groupId: Self.g1, inviterGroupDid: Self.bobG1Did,
          inviterPairwiseDid: Self.bobPairwiseDid, inviterName: "Bob", nonce: "nonce-bob-1",
          receivedAt: 1_000, groupName: "Projekat", bundle: testInviterBundle)))
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-bob-1", groupId: Self.g1),
      "Bob's invite to G1 is stored")
    return stored.id
  }

  private func joinG1ThroughBob() async throws {
    let inviteId = try await storeBobsInvite()
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: inviteId, ourDisplayName: "Carol")
    #expect(joined.value == Self.g1)
  }
}
