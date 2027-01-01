import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `MediatorRoutingRepositoryImpl`: which of our conversation DIDs the reconnect re-advertise
/// covers, and that it advertises with the shared AUTH wait. Ported from nyx-android's
/// `MediatorRoutingRepositoryImplTest`.
///
/// Android mocks the two DAOs; here the rows sit in a real SQLCipher database, read by the
/// real stores, and the clock is fixed. The direct rows come back the most recent first, so each
/// test stamps them in the order it expects them.
@Suite(.timeLimit(.minutes(1)))
struct MediatorRoutingRepositoryImplTests {
  static let peerDID = "did:peer:2.Ez6LSpeer"
  static let activeDID = "did:peer:2.Ez6LSactive"
  static let pendingDID = "did:peer:2.Ez6LSpending"
  static let closedDID = "did:peer:2.Ez6LSclosed"
  static let agedOutDID = "did:peer:2.Ez6LSagedOut"
  static let groupDID = "did:peer:2.Ez6LSgroup"
  static let secondGroupDID = "did:peer:2.Ez6LSgroup2"
  static let now: Int64 = 1_700_000_000_000
  static let ttl = AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
  static let purge = AppConstants.Mediator.attributePurge.wholeMilliseconds

  let storage: TestDatabase
  let advertiser = FakeMediatorAdvertising()
  let repository: MediatorRoutingRepositoryImpl

  init() throws {
    storage = try TestDatabase()
    repository = MediatorRoutingRepositoryImpl(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      endedMemberships: EndedGroupMembershipStore(database: storage.database),
      deviceStore: storage.deviceStore, mediatorAuthAdvertiser: advertiser,
      clock: ManualClock(wallMillis: Self.now))
  }

  // MARK: Conversation DIDs

  @Test("should list our DID on every direct conversation that is not closed")
  func listsEveryDirectConversationThatIsNotClosed() async throws {
    // Given an active chat, a scanner still waiting for its accept, and a closed row
    try await rows(
      directRow(id: "active", ourDid: Self.activeDID, status: .active, createdAt: Self.now),
      directRow(id: "pending", ourDid: Self.pendingDID, status: .pending, createdAt: Self.now - 1),
      directRow(id: "closed", ourDid: Self.closedDID, status: .closed, createdAt: Self.now - 2))

    // When
    let dids = try await repository.conversationReceiveDids()

    // Then the pending one stays in: INVITE-ACCEPT arrives on it. Nothing arrives on a closed one.
    #expect(dids == [Self.activeDID, Self.pendingDID])
  }

  @Test("should list the link DID of a paired device and the DID a linked device uses under a root")
  func listsDeviceDids() async throws {
    let devices = storage.deviceStore
    try await devices.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "android", main: true, linkOurDid: "did:peer:link",
        linkPeerDid: "did:peer:theirs"))
    try await rows(
      directRow(id: "active", ourDid: Self.activeDID, status: .active, createdAt: Self.now))
    _ = try await devices.apply(
      DeviceListRecord(rootDid: Self.activeDID, own: true, version: 1, tag: "t", blob: Data()),
      devices: [
        DeviceRecord(
          rootDid: Self.activeDID, deviceDid: "did:peer:mine", ik: Data(count: 32),
          thisDevice: true)
      ], now: Self.now)

    let dids = try await repository.conversationReceiveDids()

    #expect(dids == ["did:peer:mine", "did:peer:link"])
  }

  @Test("should not advertise the DID a linked device minted for a chat that can no longer receive")
  func leavesOutADeviceDidOfAClosedChat() async throws {
    let devices = storage.deviceStore
    try await devices.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "android", main: true, linkOurDid: "did:peer:link",
        linkPeerDid: "did:peer:theirs"))
    try await rows(
      directRow(id: "closed", ourDid: Self.closedDID, status: .closed, createdAt: Self.now))
    _ = try await devices.apply(
      DeviceListRecord(rootDid: Self.closedDID, own: true, version: 1, tag: "t", blob: Data()),
      devices: [
        DeviceRecord(
          rootDid: Self.closedDID, deviceDid: "did:peer:mine", ik: Data(count: 32),
          thisDevice: true)
      ], now: Self.now)

    let dids = try await repository.conversationReceiveDids()

    #expect(dids == ["did:peer:link"])
  }

  @Test("should read direct conversations only and leave whistles to the whistle repository")
  func readsDirectConversationsOnly() async throws {
    // Given a whistle and a group on which our DID is the participant marked as us
    try await rows(
      conversationRecord(
        id: "whistle", type: .whistle, status: .active,
        participants: [
          participant(Self.peerDID, "Org", isCurrentUser: false),
          participant(Self.activeDID, "Me", isCurrentUser: true),
        ], timestamp: Self.now),
      conversationRecord(
        id: "group", type: .group, status: .active,
        participants: [
          participant(Self.peerDID, "Sara", isCurrentUser: false),
          participant(Self.pendingDID, "Me", isCurrentUser: true),
        ], timestamp: Self.now))

    // When
    let dids = try await repository.conversationReceiveDids()

    // Then neither is read as a direct conversation: whistles and groups have sources of their own
    #expect(dids.isEmpty)
  }

  @Test("should leave out a pending direct conversation older than the invite TTL")
  func leavesOutAStalePendingConversation() async throws {
    // Given a scanner-side row whose inviter can no longer accept, next to a fresh one
    let tooOld = Self.now - Self.ttl - 60_000
    try await rows(
      directRow(id: "stale", ourDid: Self.closedDID, status: .pending, createdAt: tooOld),
      directRow(id: "fresh", ourDid: Self.pendingDID, status: .pending, createdAt: Self.now))

    // When
    let dids = try await repository.conversationReceiveDids()

    // Then the inviter refuses an expired nonce, so no accept can arrive on the stale one
    #expect(dids == [Self.pendingDID])
  }

  @Test("should keep an old active direct conversation")
  func keepsAnOldActiveConversation() async throws {
    // Given a chat that went active long ago
    try await rows(directRow(id: "old", ourDid: Self.activeDID, status: .active, createdAt: 0))

    // When / Then the TTL applies to PENDING rows only
    #expect(try await repository.conversationReceiveDids() == [Self.activeDID])
  }

  @Test("should list our group DID in every group we belong to")
  func listsOurGroupDids() async throws {
    // Given
    try await ourGroupDids(Self.groupDID, Self.secondGroupDID)

    // When
    let dids = try await repository.conversationReceiveDids()

    // Then
    #expect(dids == [Self.groupDID, Self.secondGroupDID])
  }

  @Test("should list direct DIDs before group DIDs")
  func listsDirectDidsFirst() async throws {
    // Given
    try await rows(
      directRow(id: "active", ourDid: Self.activeDID, status: .active, createdAt: Self.now))
    try await ourGroupDids(Self.groupDID)

    // When / Then
    #expect(try await repository.conversationReceiveDids() == [Self.activeDID, Self.groupDID])
  }

  @Test("should skip a direct conversation that carries no DID of ours")
  func skipsARowWithoutOurDid() async throws {
    // Given a row whose participants hold only the peer
    try await rows(
      directRow(id: "peer-only", ourDid: nil, status: .active, createdAt: Self.now),
      directRow(id: "blank", ourDid: "", status: .active, createdAt: Self.now - 1),
      directRow(id: "active", ourDid: Self.activeDID, status: .active, createdAt: Self.now - 2))

    // When / Then
    #expect(try await repository.conversationReceiveDids() == [Self.activeDID])
  }

  @Test("should list each DID once")
  func listsEachDidOnce() async throws {
    // Given the same DID on two rows and in the group table
    try await rows(
      directRow(id: "one", ourDid: Self.activeDID, status: .active, createdAt: Self.now),
      directRow(id: "two", ourDid: Self.activeDID, status: .active, createdAt: Self.now - 1))
    try await ourGroupDids(Self.groupDID, Self.activeDID, Self.groupDID)

    // When / Then
    #expect(try await repository.conversationReceiveDids() == [Self.activeDID, Self.groupDID])
  }

  @Test("should list nothing when the device has no conversations")
  func listsNothingWithoutConversations() async throws {
    // When / Then
    #expect(try await repository.conversationReceiveDids().isEmpty)
  }

  // MARK: Aged-out PENDING DIRECT DIDs

  @Test("should list our DID on a pending direct conversation from the moment it ages out")
  func listsAnAgedOutDid() async throws {
    // Given a scanner-side row just past the invite TTL, one just inside it, and the other kinds
    try await rows(
      directRow(
        id: "aged", ourDid: Self.agedOutDID, status: .pending,
        createdAt: Self.now - Self.ttl - 60_000),
      directRow(
        id: "fresh", ourDid: Self.pendingDID, status: .pending,
        createdAt: Self.now - Self.ttl + 60_000),
      directRow(id: "active", ourDid: Self.activeDID, status: .active, createdAt: 0),
      directRow(id: "closed", ourDid: Self.closedDID, status: .closed, createdAt: 0))

    // When
    let agedOut = try await repository.agedOutPendingDids()
    let receiving = try await repository.conversationReceiveDids()

    // Then a PENDING row leaves the receive list and enters this one at the same moment
    #expect(agedOut == [Self.agedOutDID])
    #expect(receiving == [Self.pendingDID, Self.activeDID])
  }

  @Test("should list a scan as waiting from the given age until it ages out")
  func listsAWaitingScan() async throws {
    // Given
    let age = AppConstants.Invite.inviteKeyTTL
    let waits = Self.now - age.wholeMilliseconds
    try await rows(
      directRow(
        id: "fresh", ourDid: Self.closedDID, status: .pending, createdAt: waits + 60_000),
      directRow(
        id: "waits", ourDid: Self.pendingDID, status: .pending, createdAt: waits - 60_000),
      directRow(
        id: "over", ourDid: Self.agedOutDID, status: .pending,
        createdAt: Self.now - Self.ttl - 60_000),
      directRow(id: "chat", ourDid: Self.activeDID, status: .active, createdAt: 0))

    // When / Then
    #expect(try await repository.waitingReceiveDids(olderThan: age) == [Self.pendingDID])
    let end = waits + Self.ttl
    #expect(Set(try await repository.scansEndAt()) == [end + 60_000, end - 60_000])
  }

  @Test("should stop listing an aged-out DID once the mediator no longer holds a wake for it")
  func stopsListingPastThePurge() async throws {
    // Given two aged-out rows, one inside the mediator's purge window and one past it
    try await rows(
      directRow(
        id: "inside", ourDid: Self.agedOutDID, status: .pending,
        createdAt: Self.now - Self.ttl - Self.purge + 60_000),
      directRow(
        id: "past", ourDid: Self.pendingDID, status: .pending,
        createdAt: Self.now - Self.ttl - Self.purge - 60_000))

    // When / Then only the one whose closing advertise can still matter is listed
    #expect(try await repository.agedOutPendingDids() == [Self.agedOutDID])
  }

  @Test("should list each aged-out DID once and skip a row with no DID of ours")
  func listsEachAgedOutDidOnce() async throws {
    // Given
    let old = Self.now - Self.ttl - 60_000
    try await rows(
      directRow(id: "one", ourDid: Self.agedOutDID, status: .pending, createdAt: old),
      directRow(id: "two", ourDid: Self.agedOutDID, status: .pending, createdAt: old),
      directRow(id: "peer-only", ourDid: nil, status: .pending, createdAt: old),
      directRow(id: "blank", ourDid: "", status: .pending, createdAt: old))

    // When / Then
    #expect(try await repository.agedOutPendingDids() == [Self.agedOutDID])
  }

  // MARK: Advertising

  @Test("should report attributes as the advertiser carries them")
  func reportsAttributesAsTheAdvertiserCarriesThem() {
    // Given
    advertiser.carries(true, false)

    // When / Then the connection's push-1 decides, as the advertiser reads it
    #expect(repository.advertisesAttributes())
    #expect(!repository.advertisesAttributes())
  }

  @Test("should advertise with the shared AUTH timeout, for the request it was given")
  func advertisesWithTheSharedTimeout() async throws {
    // When
    let request = AdvertiseRequest.listed(.conversation)
    let result = try await repository.advertise(Self.activeDID, request: request)

    // Then every advertise waits the same 30 s as the connection AUTH
    #expect(result.value != nil)
    #expect(
      advertiser.advertises == [
        .init(did: Self.activeDID, request: request, timeout: AppConstants.Mediator.authAckTimeout)
      ])
    #expect(AppConstants.Mediator.authAckTimeout == .seconds(30))
  }

  @Test("should pass the advertiser's failure through")
  func passesTheFailureThrough() async throws {
    // Given
    advertiser.answer(.error(.networkError(message: "Timeout waiting for server ACK")))

    // When
    let result = try await repository.advertise(Self.activeDID, request: .listed(.conversation))

    // Then
    guard case .error(let error) = result else {
      Issue.record("The advertiser's failure is the repository's")
      return
    }
    #expect(error.kind == .networkError)
    #expect(error.message == "Timeout waiting for server ACK")
  }

  // MARK: - Fixtures

  /// Stores `records`.
  private func rows(_ records: ConversationRecord...) async throws {
    try await storage.conversations.insertConversations(records)
  }

  /// Makes each of `dids` our own DID in a group of its own, in that order.
  private func ourGroupDids(_ dids: String...) async throws {
    for (index, did) in dids.enumerated() {
      try await storage.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: "group-\(index + 1)", groupDid: did, displayName: "Me", isSelf: true,
          addedAt: 0))
    }
  }

  private func directRow(
    id: String, ourDid: String?, status: ConversationStatus, createdAt: Int64
  ) -> ConversationRecord {
    let peer = participant(Self.peerDID, "Sara", isCurrentUser: false, joinedAt: createdAt)
    let participants =
      ourDid.map { [peer, participant($0, "Me", isCurrentUser: true, joinedAt: createdAt)] }
      ?? [peer]
    return conversationRecord(
      id: id, type: .direct, status: status, participants: participants, timestamp: createdAt)
  }
}
