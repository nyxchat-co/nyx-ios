import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// That `GroupRepositoryImpl` registers every group DID it mints with the mediator, through the
/// `MediatorAdvertising` port, before the DID is used for anything. Ported from nyx-android's
/// `GroupRepositoryImplAdvertiseTest`.
///
/// A group DID the mediator has not ACKed has no reply path: storing the group or sending an
/// accept from it first would strand every message addressed to it. Android mocks the DAOs and
/// checks the order of the calls on them; here the rows sit in a real database, and the
/// advertiser's hook reads what is written by the moment it is asked.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplAdvertiseTests {
  static let groupID = "group-uuid-1"
  static let newGroupDID = "did:key:zNewGroupDid000000000"
  static let inviterGroupDID = "did:key:zInviterGroupDid00000"
  static let inviterPairwiseDID = "did:key:zInviterPairwise00000"
  static let inviteRowID = "invite-row-1"

  let harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.newGroupDID)
  }

  // MARK: - createGroup

  @Test("should advertise the new group DID before storing the group")
  func advertisesBeforeStoringTheGroup() async throws {
    // Given the mediator ACKs the AUTH, and the advertise sees what is stored when it is made
    let seen = OSAllocatedUnfairLock(initialState: (rows: -1, groups: -1))
    let harness = harness
    harness.advertiser.onAdvertise { did in
      let rows = (try? await harness.members.findAllRowsByGroupDid(did).count) ?? -1
      let groups = (try? await harness.conversations.getConversationsByType("GROUP").count) ?? -1
      seen.withLock { $0 = (rows, groups) }
    }

    // When
    let result = await harness.repository.createGroup(groupName: "Projekat")

    // Then the DID is registered first, and only then does the group exist locally
    let group = try groupSuccess(result)
    #expect(harness.advertiser.advertises.map(\.did) == [Self.newGroupDID])
    #expect(harness.advertiser.advertises.map(\.request) == [.opening(.chat)])
    #expect(seen.withLock { $0.rows } == 0)
    #expect(seen.withLock { $0.groups } == 0)
    #expect(
      try await harness.members.getSelfMember(groupId: group.id)?.groupDid == Self.newGroupDID)
    #expect(try await harness.conversations.getConversationById(group.id) != nil)
  }

  @Test("should cut a new group's name to the limit a rename has")
  func cutsANewGroupsNameAsARenameDoes() async throws {
    let long = String(repeating: "a", count: DisplayNameSanitizer.maxCodePoints + 10)

    let group = try groupSuccess(await harness.repository.createGroup(groupName: " \(long)\n"))

    let cut = String(repeating: "a", count: DisplayNameSanitizer.maxCodePoints)
    #expect(group.name == cut)
    #expect(try await harness.conversations.getConversationById(group.id)?.displayName == cut)
  }

  @Test("should store nothing when the group DID cannot be advertised")
  func storesNothingWhenTheAdvertiseFails() async throws {
    // Given the AUTH is never ACKed
    harness.advertiser.answer(.error(.networkError(message: "Timeout waiting for server ACK")))

    // When
    let result = await harness.repository.createGroup(groupName: "Projekat")

    // Then the advertiser's error surfaces and no half-made group is left behind
    let error = try groupFailure(result)
    #expect(error.kind == .networkError)
    #expect(error.message == "Timeout waiting for server ACK")
    #expect(harness.advertiser.advertises.map(\.did) == [Self.newGroupDID])
    #expect(harness.advertiser.advertises.map(\.request) == [.opening(.chat)])
    #expect(try await harness.members.findAllRowsByGroupDid(Self.newGroupDID).isEmpty)
    #expect(try await harness.conversations.getConversationsByType("GROUP").isEmpty)
  }

  @Test("should mint the new group DID with the configured mediator origin as its service endpoint")
  func mintsTheGroupDIDWithTheMediatorOrigin() async throws {
    // When
    _ = await harness.repository.createGroup(groupName: "Projekat")

    // Then the endpoint is the build's mediator origin, routed through the fixed mediator DID
    #expect(
      harness.navia.mints == [
        .init(uri: GroupHarness.mediatorOrigin, routingKeys: [GroupHarness.mediatorDID])
      ])
  }

  @Test("should mint no group DID when the mediator origin is not configured")
  func mintsNoGroupDIDWithoutAnOrigin() async throws {
    // Given a build with no mediator URL
    let harness = try GroupHarness(mediatorOrigin: MediatorOriginConfig(origin: nil))
    harness.navia.mint(Self.newGroupDID)

    // When
    let result = await harness.repository.createGroup(groupName: "Projekat")

    // Then it fails before a DID is minted, advertised or stored
    _ = try groupFailure(result)
    #expect(harness.navia.mints.isEmpty)
    #expect(harness.advertiser.advertises.isEmpty)
    #expect(try await harness.members.findAllRowsByGroupDid(Self.newGroupDID).isEmpty)
    #expect(try await harness.conversations.getConversationsByType("GROUP").isEmpty)
  }

  // MARK: - acceptIncomingInvite

  @Test("should advertise our group DID before sending the invite accept")
  func advertisesBeforeSendingTheAccept() async throws {
    // Given a pending invite for a group we are not in yet, and a live connection
    try await givenAcceptableInvite()
    let sentBefore = OSAllocatedUnfairLock(initialState: -1)
    let harness = harness
    harness.advertiser.onAdvertise { _ in
      let sent = harness.sentMessages.count
      sentBefore.withLock { $0 = sent }
    }

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then the inviter can answer the accept, because our DID is routable before it leaves
    #expect(try groupSuccess(result) == Self.groupID)
    #expect(harness.advertiser.advertises.map(\.did) == [Self.newGroupDID])
    #expect(harness.advertiser.advertises.map(\.request) == [.opening(.chat)])
    #expect(sentBefore.withLock { $0 } == 0)
    #expect(harness.sentMessages == ["packed"])
  }

  @Test(
    "should start the Olm session from our new group DID with the keys of the invite, before the accept"
  )
  func startsTheSessionBeforeTheAccept() async throws {
    // Given a pending invite that carries the inviter's keys
    try await givenAcceptableInvite()

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then the session exists first, from our new group DID to the inviter's, on those keys
    _ = try groupSuccess(result)
    let calls = harness.naviaRepository.calls
    let startIndex = try #require(
      calls.firstIndex { if case .startRatchetSession = $0 { true } else { false } })
    let packIndex = try #require(
      calls.firstIndex { if case .packRouted = $0 { true } else { false } })
    #expect(startIndex < packIndex)
    guard case .startRatchetSession(let ourDid, let peerDid, let bundle) = calls[startIndex] else {
      Issue.record("not a session start")
      return
    }
    #expect(ourDid == Self.newGroupDID)
    #expect(peerDid == Self.inviterGroupDID)
    #expect(bundle == testInviterBundle)
  }

  @Test("should mint our group DID with the configured mediator origin as its service endpoint")
  func mintsOurGroupDIDWithTheMediatorOrigin() async throws {
    // Given
    try await givenAcceptableInvite()

    // When
    _ = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then
    #expect(
      harness.navia.mints == [
        .init(uri: GroupHarness.mediatorOrigin, routingKeys: [GroupHarness.mediatorDID])
      ])
  }

  @Test(
    "should mint no group DID and leave the invite pending when the mediator origin is not configured"
  )
  func acceptsNothingWithoutAnOrigin() async throws {
    // Given a pending invite and a build with no mediator URL
    let harness = try GroupHarness(mediatorOrigin: MediatorOriginConfig(origin: nil))
    harness.navia.mint(Self.newGroupDID)
    try await harness.invites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: Self.inviteRowID, groupId: Self.groupID, inviterGroupDid: Self.inviterGroupDID,
        inviterPairwiseDid: Self.inviterPairwiseDID, inviterName: "Bob", groupName: "Projekat",
        nonce: "nonce-bb1", receivedAt: 1_000, status: "PENDING", rk: testInviterRk))

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then nothing is minted, advertised, sent or written
    _ = try groupFailure(result)
    #expect(harness.navia.mints.isEmpty)
    #expect(harness.advertiser.advertises.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await harness.invites.getIncomingInviteById(Self.inviteRowID)?.status == "PENDING")
    #expect(try await harness.members.getAllRowsForGroup(groupId: Self.groupID).isEmpty)
  }

  @Test("should not send the invite accept when advertising fails")
  func sendsNoAcceptWhenTheAdvertiseFails() async throws {
    // Given the AUTH cannot be packed
    try await givenAcceptableInvite()
    harness.advertiser.answer(.error(.cryptoError(message: "Failed to pack AUTH message")))

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then the accept stays unsent and the invite stays pending for another try
    let error = try groupFailure(result)
    #expect(error.kind == .cryptoError)
    #expect(error.message == "Failed to pack AUTH message")
    #expect(harness.advertiser.advertises.map(\.did) == [Self.newGroupDID])
    #expect(harness.sentMessages.isEmpty)
    #expect(try await harness.invites.getIncomingInviteById(Self.inviteRowID)?.status == "PENDING")
    #expect(try await harness.members.getAllRowsForGroup(groupId: Self.groupID).isEmpty)
  }

  // MARK: - Helpers

  /// A PENDING invite to a group we are not in, from an inviter whose group DID is spoken for
  /// nowhere else on this device. No DIRECT chat backs it any more, so the accept names no
  /// pairwise DID of ours.
  private func givenAcceptableInvite() async throws {
    try await harness.invites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: Self.inviteRowID, groupId: Self.groupID, inviterGroupDid: Self.inviterGroupDID,
        inviterPairwiseDid: Self.inviterPairwiseDID, inviterName: "Bob", groupName: "Projekat",
        nonce: "nonce-bb1", receivedAt: 1_000, status: "PENDING", rk: testInviterRk))
  }
}
