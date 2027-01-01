import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// The members of `NaviaManager` that `GroupRepositoryImpl` calls, so its tests can stand a fake in
/// for the manager.
protocol GroupNaviaManaging: Sendable {
  func generateDid(uri: String, routingKeys: [String]) async throws -> String
  func packRouted(_ message: String, from: String, to: String) async throws -> RoutedFrame
  func removeDidKeysIfOpen(_ did: String) async throws
}

extension NaviaManager: GroupNaviaManaging {}

/// The group chats of this device over the group stores of NyxPersistence: nyx-android's
/// `data/repository/GroupRepositoryImpl.kt`, member by member.
///
/// Handles:
/// - Group creation with unique group DID
/// - Sending group invites via pairwise channels
/// - Accepting incoming group invites
/// - Group member management
/// - Broadcasting member lists after accepts, through a database-backed outbox that the reconnect
///   sweep replays
/// - Leaving a group, and telling its members through a second database-backed outbox the same
///   sweep replays
/// - Removing a member as the group's creator, through a third outbox the same sweep replays, and
/// applying a removal the creator sent (`docs/protocols/groups.md`, "Leaving and removal"), or
/// keeping it until a roster names the creator when we do not know who that is yet
/// - Answering an invite to a group we are already in from our group DID there, through a fourth
///   outbox the same sweep replays (E5b)
/// - Telling the add-members picker which contacts are in the group, invited, or removed by its
///   creator, so a member whose membership ended can be invited again
/// - Deleting the Navia keys of the group DIDs whose membership ended, once nothing is owed from
///   them
///
/// Our group DIDs are advertised as class `chat`.
///
/// Every store and the transaction runner work on one database. DIDs, ids and nonces compare and
/// key by their code units (`KotlinText`, `CodeUnitKey`), as Kotlin's `String` does. The log names
/// counts and error types, never a DID, an id, a nonce or a name.
///
/// The protocol's members answer an `AppResult` and do not throw, where Android's rethrow a
/// `CancellationException`: a cancelled caller gets a failure whose `AppError.cause` is the
/// `CancellationError`, with nothing logged, and its caller checks for cancellation after the call.
/// `leaveGroup` and `removeMember` run to their end even when the caller is cancelled.
public final class GroupRepositoryImpl: GroupRepository {
  /// The outcomes of a removal that wrote something to the group.
  static let writtenRemovals: Set<GroupRemoveOutcome> = [
    .removed, .removedUnknown, .removedUs,
  ]
  /// The most members of one group we keep a tombstone of without ever having known them.
  static let maxUnknownRemoved = 100

  let groupInviteStore: GroupInviteStore
  let groupMemberStore: GroupMemberStore
  let groupRosterOutboxStore: GroupRosterOutboxStore
  let groupLeaveOutboxStore: GroupLeaveOutboxStore
  let groupRemoveOutboxStore: GroupRemoveOutboxStore
  let groupInviteAnswerOutboxStore: GroupInviteAnswerOutboxStore
  let groupPendingRemovalStore: GroupPendingRemovalStore
  let groupPendingFrameStore: GroupPendingFrameStore
  let endedGroupMembershipStore: EndedGroupMembershipStore
  let conversationStore: ConversationStore
  let messageStore: MessageStore
  let naviaManager: any GroupNaviaManaging
  let naviaRepository: any NaviaRepository
  let webSocketRepository: any WebSocketRepository
  private let userRepository: any UserRepository
  let transaction: any DatabaseTransactionRunner
  let mediatorAuthAdvertiser: any MediatorAdvertising
  let mediatorDID: String
  let mediatorOrigin: MediatorOriginConfig
  let clock: any NyxClock
  let log: NyxLog
  let inviteResends = GroupInviteResendLimiter()

  /// The control outbox, which owes a member added to a group we created its name. Nil owes none.
  let controlOutbox: (@Sendable () -> any ControlOutboxRepository)?
  let receiveDids: (any ReceiveDidFactory)?
  /// Writes a mailbox DID's frames on its own link; nil sends everything on the main socket.
  let mailboxWire: (any WhistleWire)?
  let isolated: any IsolatedMailboxes
  /// Forgets the pay marks of a group we left or a member we removed.
  let payFunding: (any PayFunding)?
  /// Closes the mailbox of a group we left or were removed from; nil closes none.
  let mailboxCloser: (any MailboxClosing)?
  /// The linked devices of each member: what the frames of a group go to besides the member's own
  /// DID. Nil where no member has any.
  let devices: DeviceDirectory?
  /// What a group that is moving onto a mailbox changes for a leave: which of our DIDs it goes from
  /// and when. Nil sends every leave from our own DID.
  let groupMoves: (@Sendable () -> any GroupMoveLeave)?
  /// Told of a group we created or joined, so the account's other devices learn it. Nil tells none.
  let newChat: (any NewContactRings)?
  let catchUps: (any GroupCatchUpSchedule)?
  /// A random number from 0 up to 1, what the wait before an answer to a removal is drawn from.
  let draw: @Sendable () -> Double

  /// Ends our DID of a group we are out of: its mailbox, if it is one, is closed on the mediator
  /// and here, and the marks of `ourGroupDid` and `memberDids` are forgotten. The close may wait
  /// for a link and for its turn in the close queue, so it runs on its own.
  func endGroupDid(_ ourGroupDid: String, memberDids: [String]) async {
    guard let mailboxCloser else {
      await payFunding?.forgetMarks(of: [ourGroupDid] + memberDids)
      return
    }
    // A leave or a removal still queued from this DID goes out from its mailbox first: the
    // delivery that sends the last of them calls this again, and the mailbox closes then
    let leave = try? await groupLeaveOutboxStore.hasQueuedFrom(ourGroupDid: ourGroupDid)
    let remove = try? await groupRemoveOutboxStore.hasQueuedFrom(ourGroupDid: ourGroupDid)
    if leave != false || remove != false { return }
    Task { await mailboxCloser.closeMailbox(ourDid: ourGroupDid, peerDids: memberDids) }
  }

  /// Serialises every write to the roster outbox and every delivery from it, the same for the
  /// leave and the remove outboxes, and the deletion of an ended membership's keys against both.
  /// Deliveries from the invite answer outbox take it too, so the sweep and the delivery right
  /// after an invite never send the same answer at once; its writes need no lock, because a row
  /// is written once per invite and never queued again.
  ///
  /// Two paths work the same queue: the inbound handler (an accept queues the roster, then
  /// delivers it) and the reconnect sweep (replays whatever is still queued). A delivery reads
  /// the queue, sends, and removes each row it sent. Without the lock an accept could re-queue a
  /// recipient between that read and that remove, and the sweep would then delete the newer
  /// obligation after sending the older roster. Our own leave clears the group's roster queue,
  /// and a leave delivered by the reconnect sweep and by the leave itself at once would go out
  /// twice. The keys of a group DID are deleted only once no leave or removal is queued from it,
  /// and a late accept can queue a leave from it, so the check, the deletion and the queueing take
  /// turns. The lock covers local work only (database reads and writes, packing, deleting keys,
  /// handing frames to the socket), never a network round trip.
  let rosterLock: AsyncLock

  /// What the other devices of the account are told of a leave or a removal made here.
  /// The groups `leaveGroup` is leaving now: their queued leave is no cut-off one.
  let leavesUnderWay = OSAllocatedUnfairLock<Set<String>>(initialState: [])
  let syncRecorder = OSAllocatedUnfairLock<(any SyncRecording)?>(initialState: nil)

  /// The repository of the app's groups: every store and the transaction runner on `database`,
  /// Navia through `naviaManager` and `naviaRepository`, the group DIDs advertised through
  /// `mediatorAuthAdvertiser` and routed through `mediatorDID` (the `MediatorEndpoint`'s,
  /// Android's `BuildConfig.FIXED_MEDIATOR_DID`), with `mediatorOrigin` as the service endpoint of
  /// every group DID it mints: the mediator's own origin, the one it minted its DID with.
  public convenience init(
    database: NyxDatabase,
    naviaManager: NaviaManager,
    naviaRepository: any NaviaRepository,
    webSocketRepository: any WebSocketRepository,
    userRepository: any UserRepository,
    mediatorAuthAdvertiser: any MediatorAdvertising,
    mediatorDID: String,
    mediatorOrigin: MediatorOriginConfig,
    controlOutbox: @escaping @Sendable () -> any ControlOutboxRepository,
    isolated: any IsolatedMailboxes,
    receiveDids: (any ReceiveDidFactory)? = nil,
    mailboxWire: (any WhistleWire)? = nil,
    payFunding: (any PayFunding)? = nil,
    mailboxCloser: (any MailboxClosing)? = nil,
    groupMoves: (@Sendable () -> any GroupMoveLeave)? = nil,
    devices: DeviceDirectory? = nil,
    newChat: (any NewContactRings)? = nil,
    catchUps: (any GroupCatchUpSchedule)? = nil,
    rosterLock: AsyncLock = AsyncLock()
  ) {
    self.init(
      database: database, naviaManager: naviaManager as any GroupNaviaManaging,
      naviaRepository: naviaRepository, webSocketRepository: webSocketRepository,
      userRepository: userRepository, transaction: GRDBTransactionRunner(database: database),
      mediatorAuthAdvertiser: mediatorAuthAdvertiser,
      mediatorDID: mediatorDID, mediatorOrigin: mediatorOrigin, clock: SystemClock(),
      log: NyxLog(.groups), controlOutbox: controlOutbox, isolated: isolated,
      receiveDids: receiveDids, mailboxWire: mailboxWire, payFunding: payFunding,
      mailboxCloser: mailboxCloser, groupMoves: groupMoves, devices: devices, newChat: newChat,
      catchUps: catchUps,
      rosterLock: rosterLock)
  }

  init(
    database: NyxDatabase,
    naviaManager: any GroupNaviaManaging,
    naviaRepository: any NaviaRepository,
    webSocketRepository: any WebSocketRepository,
    userRepository: any UserRepository,
    transaction: any DatabaseTransactionRunner,
    mediatorAuthAdvertiser: any MediatorAdvertising,
    mediatorDID: String,
    mediatorOrigin: MediatorOriginConfig,
    clock: any NyxClock,
    log: NyxLog,
    controlOutbox: (@Sendable () -> any ControlOutboxRepository)? = nil,
    isolated: any IsolatedMailboxes = NoIsolatedMailboxes(),
    receiveDids: (any ReceiveDidFactory)? = nil,
    mailboxWire: (any WhistleWire)? = nil,
    payFunding: (any PayFunding)? = nil,
    mailboxCloser: (any MailboxClosing)? = nil,
    groupMoves: (@Sendable () -> any GroupMoveLeave)? = nil,
    devices: DeviceDirectory? = nil,
    newChat: (any NewContactRings)? = nil,
    catchUps: (any GroupCatchUpSchedule)? = nil,
    rosterLock: AsyncLock = AsyncLock(),
    draw: @escaping @Sendable () -> Double = { .random(in: 0..<1) }
  ) {
    self.draw = draw
    self.newChat = newChat
    self.catchUps = catchUps
    self.devices = devices
    self.groupMoves = groupMoves
    self.rosterLock = rosterLock
    self.receiveDids = receiveDids
    self.isolated = isolated
    self.mailboxWire = mailboxWire
    self.payFunding = payFunding
    self.mailboxCloser = mailboxCloser
    groupInviteStore = GroupInviteStore(database: database)
    groupMemberStore = GroupMemberStore(database: database)
    groupRosterOutboxStore = GroupRosterOutboxStore(database: database)
    groupLeaveOutboxStore = GroupLeaveOutboxStore(database: database)
    groupRemoveOutboxStore = GroupRemoveOutboxStore(database: database)
    groupInviteAnswerOutboxStore = GroupInviteAnswerOutboxStore(database: database)
    groupPendingRemovalStore = GroupPendingRemovalStore(database: database)
    groupPendingFrameStore = GroupPendingFrameStore(database: database)
    endedGroupMembershipStore = EndedGroupMembershipStore(database: database)
    conversationStore = ConversationStore(database: database)
    messageStore = MessageStore(database: database)
    self.naviaManager = naviaManager
    self.naviaRepository = naviaRepository
    self.webSocketRepository = webSocketRepository
    self.userRepository = userRepository
    self.transaction = transaction
    self.mediatorAuthAdvertiser = mediatorAuthAdvertiser
    self.mediatorDID = mediatorDID
    self.mediatorOrigin = mediatorOrigin
    self.clock = clock
    self.log = log
    self.controlOutbox = controlOutbox
  }

  // MARK: - Frames on a mailbox's own link

  /// Whether the sweep of a connection (`sweeping`) must leave what goes from `ourDid`: it is an
  /// isolated mailbox (`IsolatedMailboxes`), written only once its own link is up or for what the
  /// person does in its group.
  func leftToItsMailbox(_ ourDid: String, sweeping: Bool) async -> Bool {
    guard sweeping else { return false }
    return await isolated.isIsolated(ourDid)
  }

  /// Whether `did` is not a mailbox, so its frames go on the main socket. A closed Navia cannot
  /// tell, and reads as the main socket.
  func usesMainSocket(_ did: String) async throws -> Bool {
    guard let mailboxWire else { return true }
    do {
      return try await !mailboxWire.carries(did)
    } catch is NaviaClosedError {
      return true
    }
  }

  /// Whether any of `dids` sends on the main socket.
  func anyUsesMainSocket(_ dids: [String]) async throws -> Bool {
    for did in Set(dids) {
      if try await usesMainSocket(did) { return true }
    }
    return false
  }

  /// Writes `envelope` from `did` to `to` on `did`'s own link when `did` is a mailbox, packing it
  /// in this call. Nil for any other DID, which the caller sends on the main socket; otherwise
  /// whether the link's mediator ACKed it.
  func sentOnMailbox(_ envelope: String, from did: String, to: String) async throws -> Bool? {
    guard let answer = try await answerOnMailbox(envelope, from: did, to: to) else { return nil }
    if case .acked = answer { return true }
    return false
  }

  /// `sentOnMailbox` with the mediator's whole answer: nil for a DID that is not a mailbox, and
  /// `.failed` for a frame that could not be packed or written.
  func answerOnMailbox(_ envelope: String, from did: String, to: String) async throws
    -> AckResult?
  {
    guard let mailboxWire, try await !usesMainSocket(did) else { return nil }
    do {
      return try await mailboxWire.send(
        whistleDid: did, to: to, envelope: envelope, openNavia: true)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning("A group frame did not leave on its link: \(errorTypeName(error))")
      return .failed(reason: "A group frame was not sent")
    }
  }

  // MARK: - Group creation and management

  /// A new receive DID for a group: a mailbox with the maximum anonymity mode on, a pairwise DID of
  /// the main account otherwise.
  func mintReceiveDid(uri: String) async throws -> String {
    guard let receiveDids else {
      return try await naviaManager.generateDid(uri: uri, routingKeys: [mediatorDID])
    }
    switch await receiveDids.mint(serviceEndpoint: uri, routingKeys: [mediatorDID]) {
    case .success(let did): return did
    case .error, .loading: throw MailboxUnavailableError()
    }
  }

  public func createGroup(groupName: String) async -> AppResult<Conversation> {
    do {
      try Task.checkCancellation()
      log.info("Creating new group")

      // Cleaned and cut as a rename is, so the limit holds from the first name on
      let groupName = DisplayNameSanitizer.sanitize(groupName)
      if AndroidText.isBlank(groupName) {
        return .error(.generalError(message: "Group name is blank"))
      }

      // Generate unique group DID for this group. The service endpoint is the mediator's own
      // origin (https://host), the one it minted its DID with, from the build's mediator URL.
      guard let mediatorEndpoint = mediatorOrigin.origin else {
        return .error(.generalError(message: "Mediator origin is not configured"))
      }
      let groupDid = try await mintReceiveDid(uri: mediatorEndpoint)
      log.debug("Generated group DID")

      // Until the group is created, nothing on this device answers for the DID, while the AUTH
      // below can leave it registered with the mediator. Every exit before that (a failed AUTH, a
      // failed write, a cancellation) withdraws it as acceptIncomingInvite does. Android leaves it
      // registered (parity.md, Group DID of a failed create or accept).
      var created = false
      defer { if !created { mediatorAuthAdvertiser.advertiseLater(groupDid) } }

      // Send AUTH to register this DID with the mediator
      if let failure = try await sendAuthForDid(groupDid) { return .error(failure) }

      // Create group ID. The group conversation is stored under this same id, so a conversation
      // id and a protocol group_id are interchangeable for groups.
      let groupId = WireLimits.newID()
      let currentTime = clock.currentTimeMillis

      // Our name inside the group comes from the user profile, never from the group name
      let ourDisplayName = try await ourDisplayName()

      // Create self as first member, and as the group's creator: the only member who may remove
      // another (`docs/protocols/groups.md`, "Leaving and removal")
      try await groupMemberStore.insertMember(
        GroupMemberRecord(
          groupId: groupId, groupDid: groupDid, displayName: ourDisplayName, isSelf: true,
          addedAt: currentTime, addedByDid: nil, adminDid: groupDid))

      let selfParticipant = Participant(
        userId: groupDid, displayName: ourDisplayName, avatarUrl: nil, role: .admin,
        joinedAt: currentTime, isCurrentUser: true)
      let conversation = Conversation(
        id: groupId, name: groupName, participants: [selfParticipant], lastMessage: nil,
        unreadCount: 0, isPinned: false, createdAt: currentTime,
        updatedAt: currentTime, type: .group, status: .active, avatarUrl: nil)
      try await conversationStore.insertConversation(ConversationMapper.toEntity(conversation))
      created = true
      await newChat?.contactActive(conversationId: groupId)

      log.info("Group created successfully")
      return .success(conversation)
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      log.error("Failed to create group: \(errorTypeName(error))")
      return .error(Self.appError(error))
    }
  }

  public func getOurGroupDid(groupId: String) async throws -> String? {
    try await groupMemberStore.getOurGroupDid(groupId: groupId)
  }

  /// Each member with the picture, the nickname and the avatar seed of the contact they are, and
  /// again when any of those changes: a contact is found once for the whole list.
  public func getGroupMembers(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> {
    let combined = combineLatest([
      mapStream(groupMemberStore.getMembersForGroup(groupId: groupId)) { MemberSource.rows($0) },
      mapStream(conversationStore.observeMemberContacts()) { MemberSource.contacts($0) },
    ])
    let members = mapStreamAsync(combined) { [self] sources in
      var rows: [GroupMemberRecord] = []
      var contacts: [String: KnownContact] = [:]
      for source in sources {
        switch source {
        case .rows(let value): rows = value
        case .contacts(let value): contacts = value
        }
      }
      let firstDids = try await groupMemberStore.firstDids(groupId: groupId)
      return GroupMapper.toMemberDomainModels(rows).map { member in
        let contact = contacts[member.groupDid]
        var member = member
        member.picture = contact?.picture
        member.nickname = contact?.nickname
        member.avatarSeed = contact?.chatId ?? firstDids[member.groupDid] ?? member.groupDid
        member.chatId = contact?.chatId
        return member
      }
    }
    return distinctUntilChanged(members)
  }

  private enum MemberSource: Sendable {
    case rows([GroupMemberRecord])
    case contacts([String: KnownContact])
  }

  public func getMemberNicknames() async throws -> [String: String] {
    try await conversationStore.getMemberContacts().compactMapValues(\.nickname)
  }

  public func getGroupSenders(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> {
    mapStream(groupMemberStore.getMembersIncludingLeft(groupId: groupId)) {
      GroupMapper.toMemberDomainModels($0)
    }
  }

  /// Keyed by Swift's `String`, the type the protocol names: a group id or a DID that only
  /// canonical equivalence makes the same as another would share its entry, where Kotlin's map
  /// keeps them apart. Of two rows under one key, the later one's name stands, as Kotlin's
  /// `associate` keeps the last.
  public func getLeftMemberNames() -> AsyncThrowingStream<[String: [String: String]], any Error> {
    mapStream(groupMemberStore.getLeftMembers()) { rows in
      var names: [String: [String: String]] = [:]
      for row in rows {
        names[row.groupId, default: [:]][row.groupDid] = row.displayName
      }
      return names
    }
  }

  public func observeGroupAdmin(groupId: String) -> AsyncThrowingStream<GroupAdmin, any Error> {
    mapStreamAsync(groupMemberStore.getMembersIncludingLeft(groupId: groupId)) { [self] rows in
      try await groupAdmin(groupId: groupId, rows: rows)
    }
  }

  /// What `rows`, every row of `groupId` in join order, say about its admin.
  private func groupAdmin(groupId: String, rows: [GroupMemberRecord]) async throws -> GroupAdmin {
    guard let us = rows.first(where: \.isSelf), let recorded = us.adminDid else {
      return GroupAdmin()
    }
    guard KotlinText.equals(recorded, us.groupDid) else {
      let admin = try await groupMemberStore.currentDidOf(groupId: groupId, did: recorded)
      return GroupAdmin(
        isGone: rows.contains { KotlinText.equals($0.groupDid, admin) && $0.leftAt != nil })
    }
    var successors: [String] = []
    var unable: [String] = []
    for row in rows where !row.isSelf && row.leftAt == nil {
      if try await groupMemberStore.canTakeOver(
        groupId: groupId, ourGroupDid: us.groupDid, member: row)
      {
        successors.append(row.groupDid)
      } else {
        unable.append(row.groupDid)
      }
    }
    return GroupAdmin(
      isUs: true, successors: successors, unable: unable,
      handedToUs: try await groupMemberStore.wasHandedTo(
        groupId: groupId, ourGroupDid: us.groupDid),
      onMainDevice: try await devices?.isMain() ?? true)
  }

  public func getGroupsWeWereRemovedFrom() -> AsyncThrowingStream<Set<String>, any Error> {
    mapStream(endedGroupMembershipStore.getGroupsWeWereRemovedFrom()) { Set($0) }
  }

  public func getGroupMembersSnapshot(groupId: String) async throws -> [GroupMember] {
    GroupMapper.toMemberDomainModels(
      try await groupMemberStore.getMembersForGroupSnapshot(groupId: groupId))
  }

  public func getOtherMemberDids(groupId: String) async throws -> [String] {
    try await groupMemberStore.getOtherMemberDids(groupId: groupId)
  }

  public func hasPendingInvites(groupId: String, writtenAt: Int64) async throws -> Bool {
    try await groupInviteStore.hasPendingInviteBy(groupId: groupId, writtenAt: writtenAt)
  }

  public func getMembersJoinedAfter(groupId: String, writtenAt: Int64) async throws -> [String] {
    try await groupMemberStore.getOtherMemberDidsJoinedAfter(groupId: groupId, writtenAt: writtenAt)
  }

  /// Fails closed. A DID that one of our own self rows carries is never somebody else's, and a DID
  /// that rows in two groups carry cannot say which group a frame belongs to, so both resolve to
  /// nothing and the frame is dropped. The writes keep a group DID in one group; this covers
  /// devices that stored a duplicate before they did.
  public func findGroupIdByMemberDid(_ groupDid: String) async throws -> String? {
    let rows = try await groupMemberStore.findAllRowsByGroupDid(groupDid)
    if rows.contains(where: \.isSelf) { return nil }
    let groupIds = distinctTexts(rows.map(\.groupId))
    return groupIds.count == 1 ? groupIds[0] : nil
  }

  // MARK: - Private helpers

  /// Whether `did` is already spoken for on this device outside `groupId`.
  ///
  /// Inbound group traffic is routed by its `from` DID alone, so a group DID has to name exactly
  /// one group and nothing else. It is spoken for when:
  /// - another group has a row for it, our own self rows included;
  /// - a conversation other than this group's holds it (`ConversationMapper.claimsDid(_:_:)`): a
  ///   contact's pairwise DID or the one they moved away from, one of our own, a whistle thread
  ///   DID, or a member of another group;
  /// - it is the mediator's DID.
  ///
  /// Modelled on `WhistleRepositoryImpl.isDidAlreadyInUse`, for the paths that check one DID (an
  /// invite, an accept). The conversation lookup is a plain substring match over the participants
  /// JSON, so `%` and `_` in a peer's DID match only themselves. That JSON also carries
  /// peer-chosen display names, so every candidate is confirmed with
  /// `ConversationMapper.claimsDid(_:_:)`. A roster checks its entries against
  /// `didsClaimedOutside` instead, which reads the same three sources; the two have to stay in
  /// step.
  func isDidClaimedElsewhere(_ did: String, groupId: String) async throws -> Bool {
    if try await groupMemberStore.isGroupDidUsedOutside(groupDid: did, groupId: groupId) {
      return true
    }

    let inAnotherConversation = try await conversationStore.findAnyConversationCandidates(did)
      .contains { !KotlinText.equals($0.id, groupId) && ConversationMapper.claimsDid($0, did) }

    return inAnotherConversation || KotlinText.equals(did, mediatorDID)
  }

  /// Every DID that is spoken for on this device outside `groupId`, by the rules of
  /// `isDidClaimedElsewhere`: the group DIDs of every other group (our own self rows included),
  /// what every other conversation holds, and the mediator's DID.
  ///
  /// Two reads and one parse of each other conversation's participants, however many DIDs are
  /// then checked against the result. Call it inside the transaction that writes the members it
  /// clears, so nothing can claim a DID between the read and the write.
  func didsClaimedOutside(groupId: String) async throws -> Set<CodeUnitKey> {
    var claimed = Set(
      try await groupMemberStore.getGroupDidsOutside(groupId: groupId).map(CodeUnitKey.init))
    for participantsJson in try await conversationStore.getParticipantsOfOtherConversations(groupId)
    {
      claimed.formUnion(ConversationMapper.claimedIds(participantsJson).map(CodeUnitKey.init))
    }
    claimed.insert(CodeUnitKey(mediatorDID))
    return claimed
  }

  /// Marks an incoming invite REJECTED because it can never be accepted: its inviter's group DID
  /// cannot be written into the group (`isInviterGroupDidUnusable`), or the ratchet engine refused
  /// its keys.
  ///
  /// A retry finds the DID still in use, and the invite modal keeps offering every PENDING invite,
  /// so an invite left PENDING would fail the same way every time the user tapped accept. REJECTED
  /// is the status a user's own "no" leaves, and it takes the invite out of the pending list.
  func rejectUnusableInvite(_ inviteId: String) async throws {
    try await groupInviteStore.updateIncomingInviteStatus(
      inviteId: inviteId, status: GroupInviteStatus.rejected.rawValue)
  }

  func refusedForUnusableInviterDid() -> AppResult<String> {
    log.warning("Refusing a group invite: the inviter's group DID is already in use on this device")
    return .error(GroupFailure.inviterDidInUse.appError)
  }

  /// Whether an invite's group DID cannot be written into its group: it is the inviter's own
  /// pairwise DID, or it is spoken for elsewhere (`isDidClaimedElsewhere`).
  func isInviterGroupDidUnusable(_ invite: IncomingGroupInvite) async throws -> Bool {
    if KotlinText.equals(invite.inviterGroupDid, invite.inviterPairwiseDid) { return true }
    return try await isDidClaimedElsewhere(invite.inviterGroupDid, groupId: invite.groupId)
  }

  /// Whether `invite` would bring us back into a group whose creator removed us, and is not the
  /// creator's own (`docs/protocols/groups.md`): only the creator may undo its removal. An
  /// inviter tells only the contacts it can tie to the removal apart, so the rule is enforced here,
  /// on the device that was removed.
  ///
  /// The group counts as removed from while its most recent ended membership is the creator's
  /// removal of us, an invite that never took us in passed over
  /// (`EndedGroupMembershipStore.wereWeRemovedFrom(groupId:)`); after a later leave of our own,
  /// anybody may invite us again. The creator's own invite names its inviter as the
  /// creator (`IncomingGroupInvite.adminDid` equal to its group DID). Our rows of the group went
  /// with the removal, the creator's among them, so that word of the invite is all there is to go
  /// on: an honest member's invite names somebody else, or nobody, and is refused, while a client
  /// that names itself is not stopped here.
  func isRejoinRefused(_ invite: IncomingGroupInvite) async throws -> Bool {
    if try await !endedGroupMembershipStore.wereWeRemovedFrom(groupId: invite.groupId) {
      return false
    }
    guard let adminDid = invite.adminDid else { return true }
    return !KotlinText.equals(adminDid, invite.inviterGroupDid)
  }

  func findOurPairwiseDid(_ contactPairwiseDid: String) async throws -> String? {
    try await findDirectConversation(contactPairwiseDid)?.participants
      .first(where: \.isCurrentUser)?.userId
  }

  /// The DIRECT conversation we share with a pairwise peer, matched on DID rather than substring.
  ///
  /// The SQL can only pattern match the serialized participant JSON, which also carries
  /// peer-supplied display names, so every candidate is re-checked against `userId` exactly.
  func findDirectConversation(_ peerPairwiseDid: String) async throws -> Conversation? {
    let candidates = try await conversationStore.findDirectConversationCandidates(peerPairwiseDid)
    return ConversationMapper.firstWithParticipant(candidates, peerPairwiseDid)
      .map { ConversationMapper.toDomainModel($0) }
  }

  /// The name we know the other side of a DIRECT conversation by.
  static func peerName(of conversation: Conversation, _ peerPairwiseDid: String)
    -> String?
  {
    let others = conversation.participants.filter { !$0.isCurrentUser }
    return others.first { KotlinText.equals($0.userId, peerPairwiseDid) }?.displayName
      ?? others.first?.displayName
      ?? conversation.name
  }

  /// Registers a group DID with the mediator and waits for the ACK that names this AUTH.
  ///
  /// Group messages are addressed to DIDs the mediator has to know about first, so returning
  /// before the ACK would let the caller broadcast into a routing table that has not been updated
  /// yet.
  ///
  /// `MediatorAuthAdvertiser` owns the AUTH shape, the ACK correlation and the timeout (its 30 s
  /// default, shared with every other advertise); this method hands on its failure. The DID is
  /// new and its member row is not stored yet, so it opens as class `chat`, the class of a group
  /// DID (`docs/protocols/push.md`, "Advertise attributes and hints").
  ///
  /// - Returns: nil once the mediator ACKed; the failure otherwise.
  /// - Throws: `CancellationError` only.
  func sendAuthForDid(_ did: String) async throws -> AppError? {
    switch try await mediatorAuthAdvertiser.advertise(did, request: .opening(.chat)) {
    case .success: nil
    case .error(let failure): failure
    case .loading: GroupFailure.unexpectedResult.appError
    }
  }

  /// Creates the local conversation row for a group we just joined.
  ///
  /// Participants are filled in by `updateConversationParticipants` from the member table, so this
  /// only has to establish the row and its name. A `timer` the invite carried is the group's
  /// disappearing-messages setting from the start; a conversation that exists keeps its own
  /// unless the invite's supersedes it.
  func createGroupConversation(
    groupId: String, groupName: String, timer: ChatTimer? = nil
  ) async throws {
    // `insertConversation` is REPLACE and messages cascade on conversation delete, so re-inserting
    // an existing group conversation destroys its message history.
    if try await conversationStore.getConversationById(groupId) != nil {
      log.debug("Group conversation already exists, keeping it and its history")
      // A group we join again adopts the setting its invite carries when that supersedes the one
      // we kept
      if let timer {
        _ = try await MessageControlOps.adoptTimer(
          messageStore: messageStore, conversationStore: conversationStore, conversationId: groupId,
          timer: timer, byDid: nil, lineAt: clock.currentTimeMillis)
      }
      return
    }

    let currentTime = clock.currentTimeMillis
    let conversation = Conversation(
      id: groupId, name: groupName, participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: currentTime, updatedAt: currentTime,
      type: .group, status: .active, avatarUrl: nil,
      disappearSecs: timer?.secs ?? 0, disappearRev: timer?.rev ?? 0)
    try await conversationStore.insertConversation(ConversationMapper.toEntity(conversation))
  }

  /// Files our messages in a group we joined again under `ourNewGroupDid`. Runs before
  /// `updateConversationParticipants` rebuilds the participant list.
  ///
  /// Our messages from before the leave were sent from the group DID we left from. The leave kept
  /// that DID on the conversation's participant list as ours, but the rebuild keeps only the
  /// current members, and the chat, the chat-list preview and search know one DID per
  /// conversation as ours. Without this, our old messages would read as a stranger's, and opening
  /// the chat would mark them read. The old DID is never used again: a group DID is made for one
  /// membership and nothing is sent from it after the leave but the leave itself.
  func fileOurOldMessagesUnder(groupId: String, ourNewGroupDid: String) async throws {
    guard let conversation = try await conversationStore.getConversationById(groupId) else {
      return
    }
    let ourOldDids = ConversationMapper.toDomainModel(conversation).participants
      .filter { $0.isCurrentUser && !KotlinText.equals($0.userId, ourNewGroupDid) }
      .map(\.userId)
    if ourOldDids.isEmpty { return }
    _ = try await messageStore.reassignSender(
      conversationId: groupId, fromSenderIds: ourOldDids, toSenderId: ourNewGroupDid)
    // Our reactions are ours under the same DID: the strip highlights the reactor that is us
    _ = try await messageStore.reassignReactor(
      conversationId: groupId, fromReactorDids: ourOldDids, toReactorDid: ourNewGroupDid)
  }

  /// Rewrites the group conversation's participant list from the member table's current members;
  /// a member who left is no longer a participant.
  ///
  /// The participant list is what the chat screen reads to turn a message's sender DID into a
  /// name, so every membership change has to land here as well as in `group_members`. Roles
  /// already recorded on the conversation are preserved: the group creator stays ADMIN. A list that
  /// equals the stored one writes nothing, so a replayed roster does not bump the group.
  func updateConversationParticipants(groupId: String) async throws {
    let members = try await groupMemberStore.getMembersForGroupSnapshot(groupId: groupId)
    guard let conversation = try await conversationStore.getConversationById(groupId) else {
      return
    }

    var updated = ConversationMapper.toDomainModel(conversation)
    var existingRoles: [CodeUnitKey: ParticipantRole] = [:]
    for participant in updated.participants {
      existingRoles[CodeUnitKey(participant.userId)] = participant.role
    }

    let participants = members.map { member in
      Participant(
        userId: member.groupDid, displayName: member.displayName, avatarUrl: nil,
        role: existingRoles[CodeUnitKey(member.groupDid)] ?? .member, joinedAt: member.addedAt,
        isCurrentUser: member.isSelf)
    }
    // A roster that changes nothing (the journal replays a frame, or a peer repeats its list) must
    // not write the row. The row's time stays: a change of members is told by its own system line
    // and leaves the group where it stands in the chat list.
    if participants == updated.participants { return }
    updated.participants = participants

    try await conversationStore.updateConversation(ConversationMapper.toEntity(updated))
  }

  /// Our display name as the rest of the group sees it, read from the stored user profile.
  ///
  /// Returns an empty string when no profile name is available: peers then fall back to rendering
  /// the DID tail, which beats broadcasting a placeholder like "User" that every member would
  /// share.
  ///
  /// - Throws: `CancellationError` only.
  func ourDisplayName() async throws -> String {
    do {
      return KotlinText.trim(try await userRepository.getCurrentUser()?.displayName ?? "")
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("Could not read the profile display name")
      return ""
    }
  }

  /// Runs `body`, a delivery that throws `CancellationError` only, and answers its result, or the
  /// cancelled result when it throws.
  func reportingCancellation<Value>(_ body: () async throws -> AppResult<Value>) async
    -> AppResult<Value>
  {
    do {
      return try await body()
    } catch let cancellation as CancellationError {
      return Self.cancelled(cancellation)
    } catch {
      return .error(Self.appError(error))
    }
  }

  /// Whether `ourRow` records its own group DID as the group's creator: we created the group.
  static func isCreator(_ ourRow: GroupMemberRecord) -> Bool {
    guard let adminDid = ourRow.adminDid else { return false }
    return KotlinText.equals(adminDid, ourRow.groupDid)
  }

  /// Kotlin's `text in texts`: one of `texts` has the same code units.
  static func containsText(_ texts: [String], _ text: String) -> Bool {
    texts.contains { KotlinText.equals($0, text) }
  }

  /// Kotlin's `groupBy`: `rows` in groups of the same key, each in the order its rows stand, the
  /// groups in the order their first row stands. Keys compare by their code units.
  static func grouped<Row>(_ rows: [Row], by key: (Row) -> [String]) -> [[Row]] {
    var order: [[CodeUnitKey]] = []
    var groups: [[CodeUnitKey]: [Row]] = [:]
    for row in rows {
      let rowKey = key(row).map(CodeUnitKey.init)
      if groups[rowKey] == nil { order.append(rowKey) }
      groups[rowKey, default: []].append(row)
    }
    return order.compactMap { groups[$0] }
  }

  /// A DIDComm envelope of `type` from `from` to `to` with `body`, under a fresh message id: `id`,
  /// `type`, `from`, `to` and `body`, in that order, as org.json writes the object Android builds.
  /// It holds only texts, arrays of texts and `true`, which org.json always writes.
  static func envelope(type: DIDCommType, from: String, to: [String], body: JSONObject)
    -> String
  {
    var envelope = JSONObject()
    envelope.put("id", WireLimits.newID())
    envelope.put("type", type.rawValue)
    envelope.put("from", from)
    envelope.put("to", JSONArray(to))
    envelope.put("body", body)
    return envelope.serialized() ?? ""
  }

  /// 16 random bytes from the system's cryptographically secure generator, in lowercase hex:
  /// Android's `SecureRandom` nonce.
  static func generateSecureNonce() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<16).map { _ in
      String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator))
    }.joined()
  }

  /// `error` as the `AppError` a result carries: an `AppError` as it is, any other error as a
  /// general error with its Kotlin message (`throwableMessage(_:)`) and the error as its cause. A
  /// `NameOnlyError` (Navia's) is a general error with its name, and no cause: its values can quote
  /// DIDs.
  static func appError(_ error: any Error) -> AppError {
    if let appError = error as? AppError { return appError }
    if error is any NameOnlyError { return .generalError(message: errorTypeName(error)) }
    if let message = throwableMessage(error) {
      return .generalError(message: message, cause: error)
    }
    return .generalError(cause: error)
  }

  /// The result a cancelled caller gets: a failure whose cause is `cancellation`, which tells it
  /// from any other failure. Nothing is logged for it.
  static func cancelled<Value>(_ cancellation: CancellationError) -> AppResult<Value> {
    .error(.generalError(message: "Cancelled", cause: cancellation))
  }
}
