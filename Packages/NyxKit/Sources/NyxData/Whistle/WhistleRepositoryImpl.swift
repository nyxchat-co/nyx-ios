import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// Source side of the whistle handshake (`docs/protocols/whistles.md`, "Handshake messages").
///
/// A whistle is an ordinary pairwise DIDComm chat with a three-message handshake in front of it.
/// Everything that makes it *anonymous* happens here and nowhere else:
///
/// - **A fresh DID per whistle.** Two whistles to the same organisation are unlinkable to that
///   organisation because neither the DID nor anything in the body is reused.
/// - **No identity in the body.** `whistle-open` carries the organisation id, a nonce, the protocol
///   version, and no text. No display name, no timestamp, no device information: an app-supplied
///   clock is itself a fingerprint. The user's own display name is written to the local participant row and never leaves the device.
/// - **A nonce the organisation has to echo.** Anyone who learns a source's whistle DID could
///   otherwise send an accept and hijack the thread.
///
/// The protocol is 2.0. The first message is stored `sending` with the conversation, in one
/// transaction, before the open is packed, and it, with anything typed while the whistle is
/// `pending`, goes to the thread DID after the accept (`MessageRepository.flushWhistleQueue`).
/// Nothing but the open is ever packed to the opener DID. The accept comes from the opener DID and
/// names the thread DID in its body. The GRDB writes of each step commit in one transaction with
/// their status gate read inside it; the Navia store and the whistle link run outside it, after the
/// commit (nyx-android writes them one by one).
///
/// The whistle DID is never advertised and never leaves the device on the main socket: every frame
/// of a whistle goes on that whistle's own link, over Tor, to the mediator's onion service
/// (`WhistleWire`). An open is local first: the conversation, the pending record and the first
/// message are stored, the link is woken, and the open leaves from `onLinkUp(whistleDid:)` once the
/// link authenticates; an open the mediator has not ACKed leaves again on the next link-up.
///
/// `openWhistle` and `closeWhistle` answer with a result, never a throw: a caller cancelled while
/// one runs gets its `messageError` with the `CancellationError` as its cause, and no log line.
/// The three handlers throw `CancellationError`, and whatever failed their store work, which keeps
/// the frame in the inbound journal. DIDs, nonces and ids compare by their code units, as Kotlin's
/// `==` compares them, and no log line carries one.
public final class WhistleRepositoryImpl: WhistleRepository {
  /// The thread a rebind found changed (closed, or moved already) when it read it again inside
  /// the move's transaction; it ends the transaction, which leaves the old pair as it was.
  struct RebindSupersededError: Error {}

  static let protocolVersion = WhistleOpenBody.protocolVersion

  static let pendingWhistlesCategory = "pending_whistles"

  /// Index key inside the pending category. Cannot collide with a nonce, which is 43 base64url
  /// characters and never starts with an underscore.
  static let pendingIndexKey = "__pending_index"

  /// 32 random bytes, as the whistles protocol requires.
  static let nonceBytes = 32

  /// How long a whistle waits for its accept before the pending record is swept.
  ///
  /// Seven days rather than the invite flow's 24 hours: an organisation's inbox is staffed on
  /// working days, and the whistles protocol explicitly expects a source to sit on a PENDING
  /// whistle until somebody picks it up. Sweeping the record does not delete the conversation; it
  /// only means a very late accept can no longer be matched.
  static let pendingWhistleTTLMillis: Int64 = 7 * 24 * 60 * 60 * 1_000

  static let fieldID = "id"
  static let fieldType = "type"
  static let fieldFrom = "from"
  static let fieldTo = "to"
  static let fieldBody = "body"
  static let fieldOrgID = "org_id"
  static let fieldNonce = "nonce"
  static let fieldWhistleDid = "whistle_did"
  static let fieldOpenerDid = "opener_did"
  static let fieldConversationID = "conversation_id"
  static let fieldCreatedAt = "created_at"
  static let fieldOpenID = "open_id"
  static let fieldOpenConfirmed = "open_confirmed"
  static let fieldBusyUntilAt = "busy_until_at"
  static let fieldBusyResends = "busy_resends"
  static let fieldRetryAfter = "retry_after_s"
  static let fieldEntries = "entries"

  /// The pending state a `whistle-open` leaves behind until its accept arrives.
  struct PendingWhistle {
    let whistleDid: String
    let orgId: String
    let openerDid: String
    let conversationId: String?
    let createdAt: Int64
    let nonce: String
    /// The id of the `whistle-open` message, kept so every send of the same open carries the same
    /// id and the mediator's replay check sees one message.
    let openId: String
    /// Whether the mediator has ACKed the open: until it has, every link-up sends it again.
    var openConfirmed: Bool
    /// When a `busy` answer lets the open be sent again (epoch ms); 0 when none waits.
    var busyUntilAt: Int64 = 0
    /// How many resends a `busy` answer has caused.
    var busyResends = 0
  }

  /// One entry of the pending index: a nonce and when its record was written.
  struct IndexEntry {
    let nonce: String
    let createdAt: Int64
  }

  let orgDirectoryRepository: any OrgDirectoryRepository
  let naviaRepository: any NaviaRepository
  let whistleWire: any WhistleWire
  let messageRepository: any MessageRepository
  let conversationStore: ConversationStore
  let messageStore: MessageStore
  private let groupMemberStore: GroupMemberStore
  private let userRepository: any UserRepository
  let whistleAttachments: any WhistleAttachmentsRepository
  let transaction: any DatabaseTransactionRunner
  let mediatorDidRepository: any MediatorDidRepository
  let mediatorDID: String
  private let mediatorOrigin: MediatorOriginConfig
  let clock: any NyxClock
  let log: NyxLog

  /// Serialises every read-modify-write of the pending-whistle index.
  ///
  /// The index is a single JSON record in the Navia store, so adding a nonce means reading the
  /// list, appending, and writing it back. Four call sites reach it concurrently: opening a
  /// whistle, an incoming accept, an incoming close, and the link-up of a whistle, which is the
  /// same moment the mediator flushes whatever it queued while the app was away. Two of those interleaving loses a nonce, and a lost nonce is an
  /// accept that can never be matched: the whistle stays PENDING forever with nothing to retry.
  /// Internal, so a test can tell when an open waits on it.
  let pendingIndexLock = AsyncLock()

  /// Counts the changes of a pending record's `busy` wait, so `busyRetryAt(conversationId:)` reads
  /// the record again.
  let busyChanges = StateCell<Int>(0)

  /// The repository over the app's stores, Navia and the whistle links. `mediatorDID` is the routing key
  /// of every whistle DID (Android's `BuildConfig.FIXED_MEDIATOR_DID`, `MediatorEndpoint`'s here)
  /// and `mediatorOrigin` its service endpoint, the same one the invite and group DIDs use; with
  /// the `mediatorDidRepository`'s own DID, `mediatorDID` is one of the two DIDs of the server that
  /// no thread DID may name; `transaction` is the runner of the stores' database; `clock` gives the
  /// times stored and the pending records' age.
  public convenience init(
    orgDirectoryRepository: any OrgDirectoryRepository,
    naviaRepository: any NaviaRepository,
    whistleWire: any WhistleWire,
    messageRepository: any MessageRepository,
    conversationStore: ConversationStore,
    messageStore: MessageStore,
    groupMemberStore: GroupMemberStore,
    userRepository: any UserRepository,
    whistleAttachments: any WhistleAttachmentsRepository,
    transaction: any DatabaseTransactionRunner,
    mediatorDidRepository: any MediatorDidRepository,
    mediatorDID: String,
    mediatorOrigin: MediatorOriginConfig,
    clock: any NyxClock = SystemClock()
  ) {
    self.init(
      orgDirectoryRepository: orgDirectoryRepository, naviaRepository: naviaRepository,
      whistleWire: whistleWire,
      messageRepository: messageRepository, conversationStore: conversationStore,
      messageStore: messageStore, groupMemberStore: groupMemberStore,
      userRepository: userRepository, whistleAttachments: whistleAttachments,
      transaction: transaction, mediatorDidRepository: mediatorDidRepository,
      mediatorDID: mediatorDID, mediatorOrigin: mediatorOrigin, clock: clock,
      log: NyxLog(.whistles))
  }

  init(
    orgDirectoryRepository: any OrgDirectoryRepository,
    naviaRepository: any NaviaRepository,
    whistleWire: any WhistleWire,
    messageRepository: any MessageRepository,
    conversationStore: ConversationStore,
    messageStore: MessageStore,
    groupMemberStore: GroupMemberStore,
    userRepository: any UserRepository,
    whistleAttachments: any WhistleAttachmentsRepository,
    transaction: any DatabaseTransactionRunner,
    mediatorDidRepository: any MediatorDidRepository,
    mediatorDID: String,
    mediatorOrigin: MediatorOriginConfig,
    clock: any NyxClock,
    log: NyxLog
  ) {
    self.orgDirectoryRepository = orgDirectoryRepository
    self.naviaRepository = naviaRepository
    self.whistleWire = whistleWire
    self.messageRepository = messageRepository
    self.conversationStore = conversationStore
    self.messageStore = messageStore
    self.groupMemberStore = groupMemberStore
    self.userRepository = userRepository
    self.whistleAttachments = whistleAttachments
    self.transaction = transaction
    self.mediatorDidRepository = mediatorDidRepository
    self.mediatorDID = mediatorDID
    self.mediatorOrigin = mediatorOrigin
    self.clock = clock
    self.log = log
  }

  // MARK: - Opening

  public func openWhistle(
    orgId: String, expectedDid: String, firstMessage: String
  ) async -> AppResult<String> {
    // The text leaves without U+0000 (`docs/protocols/whistles.md`, "Messages, receipts and the
    // ratchet"): the gateway drops a basic message whose text carries one. Stripped once here so
    // the stored first message is exactly what the organisation reads after the accept. Text made
    // of U+0000 and whitespace alone is refused before anything is minted, the way the use case
    // refuses blank text.
    let text = WireLimits.withoutNul(firstMessage)
    if AndroidText.isBlank(text) {
      return .error(.validationError(message: "First message is required"))
    }
    return await checkDirectoryAndOpen(orgId, expectedDid, text)
  }

  private func checkDirectoryAndOpen(
    _ orgId: String, _ expectedDid: String, _ firstMessage: String
  ) async -> AppResult<String> {
    do {
      // STEP 1: the organisation has to be verified and open *right now*. A cached entry says what
      // was true when the list was fetched; this call is what stops a whistle going to an
      // organisation that has been suspended since (`docs/protocols/whistles.md`, "Signed
      // directory").
      switch await orgDirectoryRepository.getOrganization(id: orgId) {
      case .error(let error):
        return .error(error)
      case .loading:
        return .error(.directoryUnavailable(message: "Unexpected loading state"))
      case .success(let fresh):
        // The DID the user decided to trust has to be the DID we are about to encrypt for.
        // Without this, a mediator that can serve a validly signed newer document could swap the
        // opener DID between the moment the user read the entry and the moment they hit send, and
        // the first message, the one most likely to name names, would be encrypted for whoever it
        // chose. Refused with its own error rather than a signature or network one: the document
        // did verify, so the screen must not call it unverified, and the user has to re-read the
        // fresh entry before deciding again.
        if !KotlinText.equals(fresh.did, expectedDid) {
          log.security("Refused a whistle: the directory entry changed its DID before opening")
          return .error(
            .directoryEntryChanged(message: "Organisation DID changed since the entry was read"))
        }
        if !fresh.active {
          log.debug("Organisation is not accepting whistles")
          return .error(.organizationInactive())
        }
        return try await openVerifiedWhistle(fresh, firstMessage)
      }
    } catch is CancellationError {
      return .error(
        .messageError(message: "Could not open the whistle", cause: CancellationError()))
    } catch {
      log.error("Could not open a whistle: \(errorTypeName(error))")
      return .error(.messageError(message: "Could not open the whistle"))
    }
  }

  /// Mints the whistle DID, records the pending state, stores the conversation with the first
  /// message and wakes the whistle's link, which sends `whistle-open` once it is authenticated.
  ///
  /// Nothing here waits for a network: the open is local first, so the user sees the thread at once
  /// and Tor may take as long as it likes. The DID is registered as a whistle account when it is
  /// made, so no pack of it can reach the main socket, and it is never advertised. The pending
  /// record is written before anything can be sent, because the accept is validated against it and
  /// a delivery can beat our own local bookkeeping; a store that fails after it rolls the record
  /// and the conversation back.
  ///
  /// The open carries no text (`docs/protocols/whistles.md`, "Handshake messages"), so the first
  /// message is a row of the queue: `sending` until the accept names the thread DID, then it goes
  /// to that DID with the rest of the queue (`MessageRepository.flushWhistleQueue`). It is stored
  /// with the conversation, in one transaction, so an accept that beats a later write still finds
  /// the row to flush, and a process death cannot leave a conversation with no first message. Its
  /// id is its own: the open has another (`PendingWhistle.openId`), so the id that later reaches
  /// the organisation as a basic message was never seen on the opener DID.
  private func openVerifiedWhistle(
    _ organization: Organization, _ firstMessage: String
  ) async throws -> AppResult<String> {
    // The same service endpoint the invite and group pairwise DIDs use: the mediator's own origin
    guard let serviceEndpoint = mediatorOrigin.origin else {
      return .error(.generalError(message: "Mediator origin is not configured"))
    }
    let whistleDid: String
    switch await naviaRepository.generateWhistleDID(
      serviceEndpoint: serviceEndpoint, routingKeys: [mediatorDID])
    {
    case .success(let did): whistleDid = did
    case .error: return .error(.cryptoError(message: "Could not generate a whistle DID"))
    case .loading: return .error(.generalError(message: "Unexpected loading state"))
    }

    let nonce: String
    do {
      nonce = try generateNonce()
    } catch {
      return .error(.cryptoError(message: "Could not generate a whistle nonce"))
    }
    let conversationId = WireLimits.newID()
    let now = clock.currentTimeMillis

    let stored = try await storePendingWhistle(
      nonce: nonce, whistleDid: whistleDid, openerDid: organization.did,
      orgId: organization.id, conversationId: conversationId, createdAt: now,
      openId: WireLimits.newID())
    if !stored {
      return .error(.databaseError(message: "Could not record the pending whistle"))
    }

    // The conversation exists before the send so the user sees the thread even while the link is
    // still coming up, and the first message with it (see above).
    let conversation = try await buildConversation(
      conversationId: conversationId, organization: organization, whistleDid: whistleDid,
      createdAt: now)
    let firstMessageId = WireLimits.newID()
    do {
      try await transaction {
        _ = try await messageRepository.createConversation(conversation)
        try await storeMessage(
          messageId: firstMessageId, wireId: firstMessageId, conversationId: conversationId,
          senderDid: whistleDid,
          content: firstMessage, status: .sending, timestamp: now)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try await deletePendingWhistle(nonce)
      whistleWire.retire(whistleDid)
      return .error(.databaseError(message: "Could not create the whistle conversation"))
    }

    // The link connects and sends the open (`onLinkUp(whistleDid:)`); the open never waits here
    whistleWire.wake(whistleDid)
    log.info("Whistle opened")
    return .success(conversationId)
  }

  // MARK: - The open on the link

  /// The link of `whistleDid` is authenticated: the open that is still owed leaves, and then the
  /// queue of an accepted whistle.
  public func onLinkUp(whistleDid: String) async throws {
    if let pending = try await pendingByWhistleDid(whistleDid) {
      try await sendOwedOpen(pending)
    }
    for linked in try await linkedWhistles() where KotlinText.equals(linked.whistleDid, whistleDid)
    {
      let status = try await conversationStore.getConversationById(linked.conversationId)?.status
      guard KotlinText.equals(status ?? "", ConversationStatus.active.rawValue) else { continue }
      try await messageRepository.flushWhistleQueue(
        conversationId: linked.conversationId, includeFailed: false)
    }
  }

  /// Sends the `whistle-open` of `pending` when it is owed: it was never confirmed, or a `busy`
  /// answer asked for a wait that is over. A `busy` wait that is not over wakes the link when it
  /// ends, and a whistle that is no longer pending sends nothing.
  private func sendOwedOpen(_ pending: PendingWhistle) async throws {
    if !pending.openConfirmed {
      if try await sendOpen(pending) { try await confirmOpen(pending.nonce) }
      return
    }
    guard pending.busyUntilAt > 0, pending.busyResends < AppConstants.Whistle.busyMaxResends,
      try await isPendingWhistleConversation(pending)
    else { return }
    let now = clock.currentTimeMillis
    if pending.busyUntilAt > now {
      whistleWire.wakeAfter(pending.whistleDid, delay: .milliseconds(pending.busyUntilAt - now))
      return
    }
    guard
      let counted = try await changePendingWhistle(
        pending.nonce,
        {
          $0.busyUntilAt = 0
          $0.busyResends += 1
        })
    else { return }
    if try await sendOpen(counted) {
      whistleWire.holdFor(pending.whistleDid, duration: AppConstants.Whistle.acceptHold)
    } else {
      _ = try await changePendingWhistle(pending.nonce, { $0.busyUntilAt = now })
    }
    busyChanges.value += 1
  }

  /// Sends the `whistle-open` of `pending` on its link, under the id it was made with: true when
  /// the mediator ACKed it. Any other answer leaves it owed, and the next link-up sends it again
  /// (the pending record's expiry ends it).
  private func sendOpen(_ pending: PendingWhistle) async throws -> Bool {
    let envelope = try buildOpenEnvelope(
      messageId: pending.openId, whistleDid: pending.whistleDid, orgId: pending.orgId,
      openerDid: pending.openerDid, nonce: pending.nonce)
    let answer: AckResult
    do {
      answer = try await whistleWire.send(
        whistleDid: pending.whistleDid, to: pending.openerDid, envelope: envelope,
        openNavia: true)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning("The whistle open was not sent: \(errorTypeName(error))")
      return false
    }
    switch answer {
    case .acked:
      return true
    case .notConnected, .timedOut, .failed:
      log.info("The whistle open is still owed: the link did not answer")
    case .unpaidAgain:
      log.warning("The whistle open is still owed: it was paid for and refused")
    case .nacked(let code, _):
      log.warning("The whistle open was refused: \(code.rawValue)")
    }
    return false
  }

  /// Marks the open under `nonce` as ACKed and keeps the link up for the organisation's accept.
  private func confirmOpen(_ nonce: String) async throws {
    guard let confirmed = try await changePendingWhistle(nonce, { $0.openConfirmed = true })
    else { return }
    whistleWire.holdFor(confirmed.whistleDid, duration: AppConstants.Whistle.acceptHold)
  }

  // MARK: - Conversation plumbing

  /// The local `WHISTLE`/`PENDING` conversation for a whistle that has just been opened.
  ///
  /// The organisation participant starts on the *public opener DID* from the directory and is
  /// rebound to the per-thread DID when the accept arrives. `Conversation.displayName` already
  /// falls back to `name` for a whistle, so setting the organisation name here makes the existing
  /// chat list render it with no UI change.
  private func buildConversation(
    conversationId: String, organization: Organization, whistleDid: String, createdAt: Int64
  ) async throws -> Conversation {
    Conversation(
      id: conversationId,
      name: organization.name,
      participants: [
        Participant(
          userId: whistleDid,
          // Local only. It is written to this device's row so the chat renders the same way a
          // 1:1 does, and it is never placed in any whistle message.
          displayName: try await ourDisplayName(),
          avatarUrl: nil,
          role: .member,
          joinedAt: createdAt,
          isCurrentUser: true),
        Participant(
          userId: organization.did,
          displayName: organization.name,
          avatarUrl: organization.logoUrl,
          role: .member,
          joinedAt: createdAt,
          isCurrentUser: false),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: createdAt,
      updatedAt: createdAt,
      type: .whistle,
      status: .pending,
      avatarUrl: organization.logoUrl,
      orgId: organization.id)
  }

  /// Files the quotes of `conversationId` that name `oldDid` as the author of what they quote
  /// under `newDid`. A quote names its original by the DID the original travelled under, so after
  /// the organisation's messages are filed under `newDid` a quote that still said `oldDid` would
  /// no longer find them and would label its author with a DID tail.
  func rebindQuotes(conversationId: String, from oldDid: String, to newDid: String)
    async throws
  {
    for row in try await messageStore.getQuotingRowsOf(conversationId: conversationId) {
      guard var quote = ReplyToCodec.decode(row.replyQuote),
        KotlinText.equals(quote.senderId, oldDid)
      else { continue }
      quote.senderId = newDid
      try await messageStore.updateReplyQuote(
        messageId: row.id, quote: ReplyToCodec.encode(quote))
    }
  }

  /// Points the organisation participant at `threadDid`, leaving everything else on the row alone.
  func rebindOrganizationParticipant(_ conversation: Conversation, _ threadDid: String)
    async throws
  {
    let rebound = conversation.participants.map { participant in
      var participant = participant
      if !participant.isCurrentUser { participant.userId = threadDid }
      return participant
    }
    try await conversationStore.updateParticipants(
      conversationId: conversation.id,
      participants: ConversationMapper.serializeParticipants(rebound))
  }

  /// The conversation a pending record belongs to.
  ///
  /// By id first, which the record carries, and by the whistle DID as a fallback for a record
  /// written before that field existed. The whistle DID is unique to one whistle, so the fallback
  /// cannot collide even when two whistles are open to the same organisation.
  func resolveConversation(_ pending: PendingWhistle) async throws -> Conversation? {
    if let conversationId = pending.conversationId,
      let entity = try await conversationStore.getConversationById(conversationId)
    {
      return ConversationMapper.toDomainModel(entity)
    }
    return try await findWhistleByParticipant(pending.whistleDid)
  }

  /// The accepted (or closed) whistle whose organisation participant is `threadDid`.
  ///
  /// Deliberately the same predicate the messaging layer routes with
  /// (`ConversationStore.findPeerConversationCandidates(_:)`: DIRECT, or WHISTLE that is past
  /// PENDING), so a close can only ever reach a thread that ordinary messages could also reach. A
  /// PENDING whistle is unreachable here because its organisation participant is still the shared
  /// public opener DID.
  func findThreadConversation(_ threadDid: String) async throws -> Conversation? {
    let candidates = try await conversationStore.findPeerConversationCandidates(threadDid)
    guard let entity = ConversationMapper.firstWithParticipant(candidates, threadDid) else {
      return nil
    }
    let conversation = ConversationMapper.toDomainModel(entity)
    return conversation.type == .whistle ? conversation : nil
  }

  /// Whether some other conversation already holds `did` (`ConversationMapper.claimsDid(_:_:)`), or
  /// a known group member does.
  ///
  /// `exceptConversationId` is the whistle being accepted: its own row is skipped, since the
  /// pending record's whistle DID legitimately lives there.
  ///
  /// Both tables are consulted. A group member's DID reaches the conversation participants only
  /// once the roster has been applied, so between the invite and that update the member table is
  /// the sole record that the DID is spoken for.
  func isDidAlreadyInUse(_ did: String, exceptConversationId: String) async throws
    -> Bool
  {
    let collision = try await conversationStore.findAnyConversationCandidates(did)
      .filter { !KotlinText.equals($0.id, exceptConversationId) }
      .contains { ConversationMapper.claimsDid($0, did) }

    if collision { return true }
    return try await groupMemberStore.findMemberByGroupDid(did) != nil
  }

  func findWhistleByParticipant(_ participantDid: String) async throws -> Conversation? {
    let candidates = try await conversationStore.findWhistleConversationCandidates(participantDid)
    return ConversationMapper.firstWithParticipant(candidates, participantDid).map {
      ConversationMapper.toDomainModel($0)
    }
  }

  /// Inserts a message of the thread: `messageId` is its local id and `wireId` the id it travels
  /// under, which for a frame from the organisation is the frame's id. The caller has checked that
  /// `senderDid`'s message with that wire id is not stored.
  func storeMessage(
    messageId: String, wireId: String, conversationId: String, senderDid: String, content: String,
    status: MessageStatus, timestamp: Int64
  ) async throws {
    let message = Message(
      id: messageId, conversationId: conversationId, senderId: senderDid, content: content,
      timestamp: timestamp, status: status, type: .text, wireId: wireId)
    try await messageStore.insertNewMessage(MessageMapper.toEntity(message))
    try await conversationStore.updateTimestamp(
      conversationId: conversationId, timestamp: timestamp, now: clock.currentTimeMillis)
  }

  // MARK: - Linked whistles

  /// Every whistle that is not closed, after sweeping expired pending records: the pending ones
  /// first (a lost accept leaves the whistle `pending` with nothing to retry), then the active
  /// ones. Distinct by whistle DID.
  public func linkedWhistles() async throws -> [LinkedWhistle] {
    try await sweepExpiredPendingWhistles()
    var seen = Set<CodeUnitKey>()
    var linked: [LinkedWhistle] = []
    let rows = try await conversationStore.getConversationsByType(ConversationType.whistle.rawValue)
      .map { ConversationMapper.toDomainModel($0) }
      .filter { $0.status != .closed }
    // A lost accept leaves the whistle `pending` with nothing to retry, so those come first
    let ordered = rows.filter { $0.status == .pending } + rows.filter { $0.status != .pending }
    for row in ordered {
      guard let whistleDid = row.participants.first(where: \.isCurrentUser)?.userId else {
        continue
      }
      if seen.insert(CodeUnitKey(whistleDid)).inserted {
        linked.append(LinkedWhistle(whistleDid: whistleDid, conversationId: row.id))
      }
    }
    return linked
  }

  // MARK: - Wire format

  /// The `whistle-open` envelope, exactly as `docs/protocols/whistles.md`, "Handshake messages"
  /// defines it.
  ///
  /// Written as its own function that receives no profile, no clock, no text and no device
  /// information, so there is no field in scope here that could leak one. Adding anything to this body is a
  /// deliberate act, not an accident.
  private func buildOpenEnvelope(
    messageId: String, whistleDid: String, orgId: String, openerDid: String, nonce: String
  ) throws -> String {
    var envelope = JSONObject()
    envelope.put(Self.fieldID, messageId)
    envelope.put(Self.fieldType, DIDCommType.whistleOpen.rawValue)
    envelope.put(Self.fieldFrom, whistleDid)
    envelope.put(Self.fieldTo, JSONArray([openerDid]))
    envelope.put(
      Self.fieldBody,
      WhistleOpenBody(orgId: orgId, nonce: nonce).encoded())
    return try Self.text(of: envelope)
  }

  /// base64url without padding, over 32 bytes from `SecureRandom` (`docs/protocols/whistles.md`,
  /// "Handshake messages").
  private func generateNonce() throws -> String {
    Base64Url.encode(try SecureRandom.bytes(count: Self.nonceBytes))
  }

  /// This device's display name, for the local participant row only.
  ///
  /// Empty when there is no profile: the whistle chat labels itself with the organisation name, so
  /// nothing in the UI depends on this being filled in.
  private func ourDisplayName() async throws -> String {
    do {
      return KotlinText.trim(try await userRepository.getCurrentUser()?.displayName ?? "")
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning("Could not read the profile display name")
      return ""
    }
  }

  /// Drops a malformed or unmatched close from the opener DID, for a fixed reason that carries no
  /// identifier.
  ///
  /// - Returns: `WhistleInboundResult.unchanged`, the outcome of a dropped close.
  func dropClose(_ why: StaticString) -> WhistleInboundResult {
    log.warning("Whistle close dropped: \(why)")
    return .unchanged
  }

  /// Drops a `thread-rebind` that fails a check, for a fixed reason that carries no identifier.
  ///
  /// - Returns: `WhistleInboundResult.unchanged`, the outcome of a dropped rebind.
  func dropRebind(_ why: StaticString) -> WhistleInboundResult {
    log.warning("Whistle rebind dropped: \(why)")
    return .unchanged
  }

  /// Drops a malformed or unmatched accept.
  ///
  /// `why` is one of a fixed set of our own strings, never a DID, a nonce or anything else the
  /// message carried. A hijack attempt that guessed a whistle DID must not have that guess written
  /// to a log for it.
  ///
  /// - Returns: `WhistleInboundResult.unchanged`, the outcome of a dropped accept.
  func dropAccept(_ why: StaticString) -> WhistleInboundResult {
    log.warning("Whistle accept dropped: \(why)")
    return .unchanged
  }

  /// The JSON text of `object`, as org.json's `toString()` writes it.
  ///
  /// - Throws: `UnwritableEnvelopeError` where `toString()` returns null, for an object holding a
  ///   NaN or an infinity, which none of these does.
  static func text(of object: JSONObject) throws -> String {
    guard let text = object.serialized() else { throw UnwritableEnvelopeError() }
    return text
  }
}
