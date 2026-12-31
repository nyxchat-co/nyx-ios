import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// The one member of `NaviaManager` that `ContactVerificationRepositoryImpl` calls, so its tests
/// can stand a fake in for the manager.
protocol DidKeyRemoving: Sendable {
  func removeDidKeysIfOpen(_ did: String) async throws
}

extension NaviaManager: DidKeyRemoving {}

/// The one member of the message repository that a merge calls.
public protocol ChatFolding: Sendable {
  func foldDirectConversation(_ conversationId: String, into keptId: String) async throws -> Bool
}

extension MessageRepositoryImpl: ChatFolding {}

/// `ContactVerificationRepository` over the conversation, contact and control-outbox stores.
///
/// ## Receiving a `contact-confirm`
/// A proof answers one of the codes this device still shows and never exported
/// (`ContactFingerprint.confirmProof`): the contact read it off this screen. The chat is verified
/// in one write.
///
/// ## Sending one
/// `confirmInPerson` marks the chat and queues the frame in `message_control_outbox` in one
/// transaction; the control outbox sends it. The row is keyed by chat and recipient, so a repeated
/// tap moves the one row on and never queues a second frame.
///
/// ## Merging
/// `mergeChats` queues the `contact-merge` in the kept chat first and folds the other chat after,
/// so a failure in between leaves the peer's fold to be asked again and never a chat that only
/// this side lost. The peer's side is `applyContactMerge`.
///
/// ## Silent chats
/// After a restore a chat has no session until the contact answers, and one whose contact has
/// moved since the backup never gets one. No code ends at such a chat (`knownTags`, `recognise`):
/// it is answered like a stranger's and makes a chat of its own. Nothing the two sides hold proves
/// that the person with the code is the contact of the old chat.
///
/// ## One write per activation
/// `activateScan` and `activateShownInvite` turn a PENDING row ACTIVE and verify it in a single
/// statement, so a process that dies in between leaves either both or neither, and a redelivered
/// accept has nothing left to redo.
public final class ContactVerificationRepositoryImpl: ContactVerificationRepository {
  private let conversationStore: ConversationStore
  private let contactStore: ContactStore
  private let outboxStore: MessageControlOutboxStore
  private let transaction: any DatabaseTransactionRunner
  private let advertiser: any MediatorAdvertising
  private let navia: any DidKeyRemoving
  private let folding: any ChatFolding
  private let shownCodes: @Sendable () async -> [ShownCode]
  private let parkMerge:
    @Sendable (_ ourDid: String, _ peerDid: String, _ oldChatId: String) async -> Bool
  private let sessionCount: @Sendable (_ ourDid: String, _ peerDid: String) async throws -> Int
  private let clock: any NyxClock
  private let log: NyxLog

  public convenience init(
    conversationStore: ConversationStore, contactStore: ContactStore,
    outboxStore: MessageControlOutboxStore, transaction: any DatabaseTransactionRunner,
    advertiser: any MediatorAdvertising, naviaManager: NaviaManager,
    folding: any ChatFolding, shownCodes: @escaping @Sendable () async -> [ShownCode],
    parkMerge:
      @escaping @Sendable (_ ourDid: String, _ peerDid: String, _ oldChatId: String) async
      -> Bool,
    sessionCount: @escaping @Sendable (_ ourDid: String, _ peerDid: String) async throws -> Int
  ) {
    self.init(
      conversationStore: conversationStore, contactStore: contactStore, outboxStore: outboxStore,
      transaction: transaction, advertiser: advertiser, navia: naviaManager, folding: folding,
      shownCodes: shownCodes, parkMerge: parkMerge, sessionCount: sessionCount,
      clock: SystemClock(), log: NyxLog(.contacts))
  }

  init(
    conversationStore: ConversationStore, contactStore: ContactStore,
    outboxStore: MessageControlOutboxStore, transaction: any DatabaseTransactionRunner,
    advertiser: any MediatorAdvertising, navia: any DidKeyRemoving, folding: any ChatFolding,
    shownCodes: @escaping @Sendable () async -> [ShownCode],
    parkMerge:
      @escaping @Sendable (_ ourDid: String, _ peerDid: String, _ oldChatId: String) async
      -> Bool,
    sessionCount: @escaping @Sendable (_ ourDid: String, _ peerDid: String) async throws -> Int,
    clock: any NyxClock, log: NyxLog
  ) {
    self.conversationStore = conversationStore
    self.contactStore = contactStore
    self.outboxStore = outboxStore
    self.transaction = transaction
    self.advertiser = advertiser
    self.navia = navia
    self.folding = folding
    self.shownCodes = shownCodes
    self.parkMerge = parkMerge
    self.sessionCount = sessionCount
    self.clock = clock
    self.log = log
  }

  public func applyContactConfirm(
    conversationId: String, peerDid: String, ourDid: String, proof: [UInt8]
  ) async throws -> Bool {
    guard let chat = try await conversationStore.getConversationById(conversationId),
      isActiveDirect(chat)
    else { return false }
    let pairFp = ContactFingerprint.pairFp(ourDid, peerDid)
    guard
      await shownCodes().contains(where: {
        ContactFingerprint.isConfirmProof(
          nonce: $0.nonce, pairFp: pairFp, codeDid: $0.did, proof: proof)
      })
    else { return false }
    _ = try await conversationStore.markVerified(
      conversationId: conversationId, via: VerifiedVia.scan.rawValue, at: clock.currentTimeMillis)
    return true
  }

  public func applyContactMerge(
    conversationId: String, peerDid: String, ourDid: String, merge: ContactMergeBody
  ) async throws -> Bool {
    guard let old = try await conversationStore.getConversationById(conversationId),
      isKeepable(old), let pair = Self.pairSecret(of: old),
      ContactFingerprint.isMergeProof(
        pair: pair, didNewSelf: merge.didNewSelf, didNewPeer: merge.didNewPeer, proof: merge.proof)
    else { return false }
    func named() async throws -> ConversationRecord? {
      try await conversationStore.getActiveDirectConversations().first { chat in
        chat.id != conversationId
          && Self.sidesOf(chat).map { $0.ours == merge.didNewPeer && $0.peer == merge.didNewSelf }
            == true
      }
    }
    if let fresh = try await named() {
      return try await folding.foldDirectConversation(fresh.id, into: conversationId)
    }
    // Not active yet: the frame can pass our own accept to the mediator. The proof holds, so the
    // merge waits on the accept.
    guard await parkMerge(merge.didNewPeer, merge.didNewSelf, conversationId) else { return false }
    // The chat may have gone active while the merge was kept, after the accept read its record
    if let fresh = try await named() {
      return try await folding.foldDirectConversation(fresh.id, into: conversationId)
    }
    return true
  }

  public func foldInto(folding foldedId: String, keeping: String) async throws -> String? {
    guard let folded = try await conversationStore.getConversationById(foldedId),
      isActiveDirect(folded),
      let kept = try await conversationStore.getConversationById(keeping), isKeepable(kept),
      try await self.folding.foldDirectConversation(foldedId, into: keeping)
    else { return nil }
    return keeping
  }

  public func confirmInPerson(conversationId: String, codeDid: String, nonce: String) async throws
    -> Bool
  {
    try await transaction { [self] () -> Bool in
      guard let chat = try await conversationStore.getConversationById(conversationId),
        isActiveDirect(chat), let sides = Self.sidesOf(chat)
      else { return false }
      let now = clock.currentTimeMillis
      _ = try await conversationStore.markVerified(
        conversationId: conversationId, via: VerifiedVia.scan.rawValue, at: now)
      try await queue(
        .confirm, conversationId: conversationId, peer: sides.peer,
        payload: Base64Url.encode(
          ContactFingerprint.confirmProof(
            nonce: nonce, pairFp: ContactFingerprint.pairFp(sides.ours, sides.peer),
            codeDid: codeDid)),
        now: now)
      return true
    }
  }

  public func mergeChats(keeping: String, folding foldedId: String) async throws -> Bool {
    guard keeping != foldedId,
      let kept = try await conversationStore.getConversationById(keeping),
      let folded = try await conversationStore.getConversationById(foldedId),
      isKeepable(kept), isActiveDirect(folded), let pair = Self.pairSecret(of: kept),
      let old = Self.sidesOf(kept), let fresh = Self.sidesOf(folded)
    else { return false }
    let body = ContactMergeBody(
      didNewSelf: fresh.ours, didNewPeer: fresh.peer,
      proof: ContactFingerprint.mergeProof(
        pair: pair, didNewSelf: fresh.ours, didNewPeer: fresh.peer))
    // One row per folded chat: two chats folded into the same old one owe two frames
    try await queue(
      .merge, conversationId: keeping, peer: old.peer,
      payload: body.encoded().serialized() ?? "", now: clock.currentTimeMillis,
      wireId: foldedId)
    return try await self.folding.foldDirectConversation(foldedId, into: keeping)
  }

  public func releaseScanDid(_ did: String) async {
    // Past the point of no return: the row is gone, so letting go of its DID is not cancellable
    await Task { [self] in
      advertiser.advertiseLater(did)
      do {
        try await navia.removeDidKeysIfOpen(did)
      } catch {
        log.warning("Could not let go of a scan's DID: \(errorTypeName(error))")
      }
    }.value
  }

  public func recordScan(conversationId: String, intake: ScanIntake, nonce: String) async throws
    -> Bool
  {
    let kept = KotlinText.isBlank(nonce) ? nil : nonce
    return try await conversationStore.setScan(
      conversationId: conversationId, intake: intake.rawValue, nonce: kept) > 0
  }

  public func knownTags(codeDid: String, nonce: String) async throws -> [[UInt8]] {
    var tags: [[UInt8]] = []
    for chat in try await conversationStore.getKeptDirectConversations(includingBlocked: false) {
      guard let pair = Self.pairSecret(of: chat), try await !isSilent(chat) else { continue }
      tags.append(ContactFingerprint.knownTag(pair: pair, codeDid: codeDid, nonce: nonce))
    }
    return tags
  }

  public func recognise(
    known: KnownTags, codeDid: String, nonce: String, excluding: String?, includingBlocked: Bool
  ) async throws -> KnownChat? {
    let nicknames = try await nicknames()
    for chat in try await conversationStore.getKeptDirectConversations(
      includingBlocked: includingBlocked)
    {
      guard chat.id != excluding, let pair = Self.pairSecret(of: chat),
        known.contains(ContactFingerprint.knownTag(pair: pair, codeDid: codeDid, nonce: nonce)),
        let sides = Self.sidesOf(chat, nickname: nicknames[chat.id])
      else { continue }
      if !chat.blocked, try await isSilent(chat) { continue }
      return KnownChat(conversationId: chat.id, contactName: sides.shownName)
    }
    return nil
  }

  /// Whether this device has no session with the chat's peer.
  private func isSilent(_ chat: ConversationRecord) async throws -> Bool {
    guard let sides = Self.sidesOf(chat) else { return true }
    return try await sessionCount(sides.ours, sides.peer) == 0
  }

  public func activateScan(conversationId: String, shown: Bool, pair: [UInt8]?) async throws
    -> Bool
  {
    let activated =
      try await conversationStore.activateScan(
        conversationId: conversationId, shown: shown, via: VerifiedVia.invite.rawValue,
        at: clock.currentTimeMillis, pair: pair.map(Base64Url.encode)) > 0
    if activated { try await readvertiseOurDid(in: conversationId) }
    return activated
  }

  public func activateShownInvite(conversationId: String) async throws -> Bool {
    let activated =
      try await conversationStore.activateVerified(
        conversationId: conversationId, via: VerifiedVia.invite.rawValue,
        at: clock.currentTimeMillis) > 0
    if activated { try await readvertiseOurDid(in: conversationId) }
    return activated
  }

  public func markVerified(conversationId: String, via: VerifiedVia) async throws -> Bool {
    try await transaction { [self] () -> Bool in
      guard let chat = try await conversationStore.getConversationById(conversationId),
        isActiveDirect(chat)
      else { return false }
      return try await conversationStore.markVerified(
        conversationId: conversationId, via: via.rawValue, at: clock.currentTimeMillis) > 0
    }
  }

  public func clearVerification(conversationId: String) async throws -> Bool {
    try await conversationStore.clearVerified(conversationId: conversationId) > 0
  }

  public func securityOf(conversationId: String) async throws -> ContactSecurity? {
    guard let chat = try await conversationStore.getConversationById(conversationId),
      isActiveDirect(chat)
    else { return nil }
    let contact = try await contactStore.getContactById(conversationId)
    guard let sides = Self.sidesOf(chat, nickname: contact?.nickname) else { return nil }
    return ContactSecurity(
      contactName: sides.shownName, nickname: sides.nickname,
      theirName: contact?.displayName ?? sides.peerName, verified: chat.verifiedVia != nil,
      digits: ContactFingerprint.digits(sides.ours, sides.peer),
      link: VerifyLinkCodec.encode(mine: sides.ours, theirs: sides.peer),
      picture: ConversationMapper.toDomainModel(
        chat, local: try await conversationStore.contactLocal(of: conversationId)
      ).pictureRef)
  }

  public func resolveLink(_ link: VerifyLink) async throws -> LinkMatch {
    let nicknames = try await nicknames()
    for chat in try await conversationStore.getActiveDirectConversations() {
      guard let sides = Self.sidesOf(chat, nickname: nicknames[chat.id]) else { continue }
      let ours = ContactFingerprint.fp(sides.ours)
      let peer = ContactFingerprint.fp(sides.peer)
      if link.sender == peer && link.receiver == ours {
        return .match(conversationId: chat.id, contactName: sides.shownName)
      }
      if link.sender == ours && link.receiver == peer { return .own }
    }
    return .none
  }

  /// Queues `payload` as a control frame of `kind` for `peer` in `conversationId`, strictly later
  /// than any row it replaces, so an ACK in flight cannot remove the new one.
  private func queue(
    _ kind: ControlOutboxKind, conversationId: String, peer: String, payload: String, now: Int64,
    wireId: String = ""
  ) async throws {
    let existing = try await outboxStore.queuedAt(
      kind: kind.rawValue, conversationId: conversationId, targetSenderDid: "",
      targetWireId: wireId, recipientDid: peer)
    try await outboxStore.enqueue(
      MessageControlOutboxRecord(
        kind: kind.rawValue, conversationId: conversationId, targetWireId: wireId,
        recipientDid: peer,
        queuedAt: existing.map { max(now, $0 + 1) } ?? now, payload: payload))
  }

  /// Asks the advertise writer to advertise our DID in `conversationId` again, as the chat now
  /// stands.
  private func readvertiseOurDid(in conversationId: String) async throws {
    guard let chat = try await conversationStore.getConversationById(conversationId),
      let ours = Self.ourDid(of: chat)
    else { return }
    advertiser.advertiseLater(ours)
  }

  /// An active direct chat a merge may fold into: not blocked and not hidden, the chats that are
  /// never tagged.
  private func isKeepable(_ chat: ConversationRecord) -> Bool {
    isActiveDirect(chat) && !chat.blocked && !chat.isHidden
  }

  private func isActiveDirect(_ chat: ConversationRecord) -> Bool {
    chat.type == ConversationType.direct.rawValue
      && chat.status == ConversationStatus.active.rawValue
  }

  /// The chat's pair secret, or nil when it has none or it is not 32 bytes.
  private static func pairSecret(of chat: ConversationRecord) -> [UInt8]? {
    chat.pairSecret.flatMap { Base64Url.decode($0, length: ContactFingerprint.pairSecretBytes) }
      .map { [UInt8]($0) }
  }

  private static func ourDid(of chat: ConversationRecord) -> String? {
    ConversationMapper.toDomainModel(chat).participants.first(where: \.isCurrentUser)?.userId
  }

  private struct Sides {
    var ours: String
    var peer: String
    var peerName: String
    var nickname: String?

    /// The name the user knows the contact by: the nickname, else the name they chose.
    var shownName: String { nickname ?? peerName }
  }

  /// The nickname the user gave each contact, by contact id.
  private func nicknames() async throws -> [String: String] {
    var byId: [String: String] = [:]
    for contact in try await contactStore.getContactsWithNickname() {
      if let nickname = contact.nickname { byId[contact.id] = nickname }
    }
    return byId
  }

  /// The two sides of a direct chat, or nil when a row does not name both.
  private static func sidesOf(_ chat: ConversationRecord, nickname: String? = nil) -> Sides? {
    let participants = ConversationMapper.toDomainModel(chat).participants
    guard let ours = participants.first(where: \.isCurrentUser)?.userId, !KotlinText.isBlank(ours),
      let peer = participants.first(where: { !$0.isCurrentUser }), !KotlinText.isBlank(peer.userId),
      !KotlinText.equals(peer.userId, ours)
    else { return nil }
    return Sides(ours: ours, peer: peer.userId, peerName: peer.displayName, nickname: nickname)
  }
}
