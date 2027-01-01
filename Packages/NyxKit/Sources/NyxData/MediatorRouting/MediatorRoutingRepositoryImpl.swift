import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// Reads our receive DIDs out of the database and advertises through `MediatorAuthAdvertiser`
/// (`MediatorAdvertising`).
///
/// Nothing here logs a DID: which DIDs one device receives on is the linkage the mediator already
/// holds and that no log may repeat. The advertiser logs failures without the DID as well.
public final class MediatorRoutingRepositoryImpl: MediatorRoutingRepository {
  private let conversationStore: ConversationStore
  private let groupMemberStore: GroupMemberStore
  private let endedMemberships: EndedGroupMembershipStore
  private let deviceStore: DeviceStore?
  private let mediatorAuthAdvertiser: any MediatorAdvertising
  private let clock: any NyxClock

  public convenience init(
    conversationStore: ConversationStore,
    groupMemberStore: GroupMemberStore,
    endedMemberships: EndedGroupMembershipStore,
    deviceStore: DeviceStore? = nil,
    mediatorAuthAdvertiser: any MediatorAdvertising
  ) {
    self.init(
      conversationStore: conversationStore, groupMemberStore: groupMemberStore,
      endedMemberships: endedMemberships,
      deviceStore: deviceStore, mediatorAuthAdvertiser: mediatorAuthAdvertiser,
      clock: SystemClock())
  }

  init(
    conversationStore: ConversationStore,
    groupMemberStore: GroupMemberStore,
    endedMemberships: EndedGroupMembershipStore,
    deviceStore: DeviceStore? = nil,
    mediatorAuthAdvertiser: any MediatorAdvertising,
    clock: any NyxClock
  ) {
    self.conversationStore = conversationStore
    self.groupMemberStore = groupMemberStore
    self.endedMemberships = endedMemberships
    self.deviceStore = deviceStore
    self.mediatorAuthAdvertiser = mediatorAuthAdvertiser
    self.clock = clock
  }

  public func conversationReceiveDids() async throws -> [String] {
    let now = clock.currentTimeMillis
    let directDids = try await directConversations()
      .filter { Self.canStillReceive($0, now: now) }
      .compactMap(Self.ourDid)

    let roots = directDids + (try await groupMemberStore.getAllOurGroupDids())
    let dids = (try await speakingAs(roots)) + (try await deviceReceiveDids())
    return distinctTexts(dids.filter { !AndroidText.isBlank($0) })
  }

  public func endedGroupReceiveDids() async throws -> [String] {
    try await speakingAs(try await endedMemberships.getDidsWithKeys())
  }

  public func waitingReceiveDids(olderThan age: Duration) async throws -> [String] {
    let now = clock.currentTimeMillis
    return try await speakingAs(
      try await waitingScans(now: now)
        .filter { now - $0.createdAt > age.wholeMilliseconds }
        .compactMap(Self.ourDid))
  }

  public func scansEndAt() async throws -> [Int64] {
    try await waitingScans(now: clock.currentTimeMillis)
      .map { $0.createdAt + AppConstants.Invite.pendingRequestTTL.wholeMilliseconds }
  }

  private func waitingScans(now: Int64) async throws -> [Conversation] {
    try await directConversations()
      .filter { $0.status == .pending && Self.canStillReceive($0, now: now) }
  }

  /// The DIDs this install receives on for the conversation DIDs `roots`: the main device (and an
  /// account of one device) speaks as the roots themselves, a linked device as the DID it minted
  /// under each root, and has none for a root it has not minted one under yet.
  private func speakingAs(_ roots: [String]) async throws -> [String] {
    guard let deviceStore, try await deviceStore.ownDevices().contains(where: \.main) else {
      return roots
    }
    let own = Dictionary(
      try await deviceStore.thisDevices().map { ($0.rootDid, $0.deviceDid) },
      uniquingKeysWith: { first, _ in first })
    return roots.compactMap { own[$0] }
  }

  /// The link DID of each device we are paired with, advertised without a wake. The DID a linked
  /// device uses under a root comes through `speakingAs`, so it is advertised only while the
  /// chat of the root can still receive.
  private func deviceReceiveDids() async throws -> [String] {
    guard let deviceStore else { return [] }
    return try await deviceStore.ownDevices().map(\.linkOurDid)
  }

  /// Read from the same rows as `conversationReceiveDids()`, by the same age (`canStillReceive`): a
  /// row leaves that list and enters this one at the same moment. The mediator purges a DID's
  /// attributes `AppConstants.Mediator.attributePurge` after their last refresh, and the last
  /// advertise that gave this DID a wake went out before the row aged out, so past the window
  /// nothing on the mediator still wakes it.
  public func agedOutPendingDids() async throws -> [String] {
    let now = clock.currentTimeMillis
    let window =
      AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
      + AppConstants.Mediator.attributePurge.wholeMilliseconds
    let dids = try await directConversations()
      .filter { $0.status == .pending && !Self.canStillReceive($0, now: now) }
      .filter { now - $0.createdAt <= window }
      .compactMap(Self.ourDid)
    return distinctTexts(dids.filter { !AndroidText.isBlank($0) })
  }

  public func advertisesAttributes() -> Bool {
    mediatorAuthAdvertiser.carriesAttributes()
  }

  // The advertiser's default timeout is the shared 30 s AUTH wait; every advertise uses it.
  public func advertise(_ did: String, request: AdvertiseRequest) async throws -> AppResult<Void> {
    try await mediatorAuthAdvertiser.advertise(did, request: request)
  }

  /// Every DIRECT conversation, the most recent first.
  private func directConversations() async throws -> [Conversation] {
    try await conversationStore.getConversationsByType(ConversationType.direct.rawValue)
      .map { ConversationMapper.toDomainModel($0) }
  }

  /// Our DID on `conversation`: the participant marked as us.
  private static func ourDid(_ conversation: Conversation) -> String? {
    conversation.participants.first { $0.isCurrentUser }?.userId
  }

  /// ACTIVE always; CLOSED never; PENDING only while the inviter can still accept.
  ///
  /// A PENDING DIRECT row is the scanner waiting for INVITE-ACCEPT. The inviter accepts nothing for
  /// a nonce older than `AppConstants.Invite.pendingRequestTTL`, counted from when it generated the
  /// QR code, which is before the scan that created this row. So once this row is older than the TTL,
  /// no genuine accept that was delivered promptly can still arrive for it.
  ///
  /// The age is read from the row's timestamp, which starts as its creation time but is not frozen
  /// there. An inbound message is filed by its `from` alone, so a message from the peer that
  /// arrives before its INVITE-ACCEPT is applied lands in a PENDING row for that peer, and storing
  /// it moves the row's timestamp to the message's arrival. Each such message restarts this row's
  /// window, so its DID can stay advertised for up to the TTL after the last one, longer than the
  /// TTL from the scan. That includes a row the accept is not addressed to (the same QR code
  /// scanned twice), which can never go live. It lasts only until the accept lands: the accept
  /// moves the messages of every other PENDING row for the peer into the row that goes ACTIVE, and
  /// deletes those rows.
  ///
  /// The bound covers advertising only. The INVITE-ACCEPT handler has no age check, on purpose:
  /// navia-server queues have no TTL, so a genuine accept can be delivered late, and refusing it
  /// would leave the inviter ACTIVE and this side PENDING.
  private static func canStillReceive(_ conversation: Conversation, now: Int64) -> Bool {
    switch conversation.status {
    case .active: true
    case .closed: false
    case .pending:
      now - conversation.createdAt <= AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
    }
  }
}
