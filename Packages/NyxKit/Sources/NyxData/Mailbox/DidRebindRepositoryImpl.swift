import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import os

/// The receiving half of a `did-rebind`: the peer of a direct chat moves to a new mailbox DID `N`
/// with a whole bundle of it, inside the pair's ratchet session.
///
/// Applied only when every check holds, and otherwise dropped before anything is written: the
/// frame came inside the ratchet, `from` is the peer of an active direct chat whose own DID is
/// `to[0]`, the body names a well-formed `N` that is none of our DIDs, the peer's old DID, a
/// server's or one another chat uses, and the bundle is whole, ML-KEM key included. A bundle
/// without it is refused: a rebind never falls back to a session that is not post-quantum.
///
/// Then, in one transaction: the old sessions go, a fresh outbound session to `N` starts from the
/// bundle (so SPQR starts again from it), the peer's messages and tombstones are filed under `N`,
/// the quotes that name the old DID name `N`, and the contact and the participant point at `N`.
/// There is no answer; the first frame to `N` is the confirmation. A replay finds the old DID
/// unknown and does nothing. A log line names no DID.
///
/// While our own move of the chat waits for its answer, `to[0]` may also be our new DID: the
/// contact took our move first. When both ends moved at once, each rebind left on the session the
/// other one drops, and neither answer would ever come. The end whose old DID sorts first keeps its
/// move and drops the contact's; the other gives its own up and applies it.
public final class DidRebindRepositoryImpl: DidRebindRepository {
  private struct RebindSupersededError: Error {}

  private let naviaRepository: any NaviaRepository
  private let conversationStore: ConversationStore
  private let messageStore: MessageStore
  private let contactStore: ContactStore
  private let groupMemberStore: GroupMemberStore
  private let groupInviteStore: GroupInviteStore
  private let mediatorDidRepository: any MediatorDidRepository
  private let mediatorDID: String
  private let forgetMarks: @Sendable (String) async -> Void
  private let followDevices:
    @Sendable (_ ourDid: String, _ oldRoot: String, _ newRoot: String, _ list: Data?) async throws
      -> Void
  private let groupMoves: (@Sendable () -> any GroupMoveLeave)?
  /// Looks for a group's admin again once a member's row moved.
  private let settleAdmin: @Sendable (_ groupId: String) async -> Void
  private let chatMoves: @Sendable () -> any ChatMoves
  private let readvertise: @Sendable (String) -> Void
  private let backupOutdated: @Sendable () -> Void
  private let rosterLock: AsyncLock
  private let log: NyxLog

  public convenience init(
    naviaRepository: any NaviaRepository, conversationStore: ConversationStore,
    messageStore: MessageStore, contactStore: ContactStore, groupMemberStore: GroupMemberStore,
    groupInviteStore: GroupInviteStore,
    mediatorDidRepository: any MediatorDidRepository, mediatorDID: String,
    forgetMarks: @escaping @Sendable (String) async -> Void = { _ in },
    followDevices: @escaping @Sendable (String, String, String, Data?) async throws -> Void = {
      _, _, _, _ in
    },
    groupMoves: (@Sendable () -> any GroupMoveLeave)? = nil,
    chatMoves: @escaping @Sendable () -> any ChatMoves = { NoChatMoves() },
    readvertise: @escaping @Sendable (String) -> Void = { _ in },
    backupOutdated: @escaping @Sendable () -> Void = {},
    rosterLock: AsyncLock = AsyncLock(),
    settleAdmin: @escaping @Sendable (String) async -> Void = { _ in }
  ) {
    self.init(
      naviaRepository: naviaRepository, conversationStore: conversationStore,
      messageStore: messageStore, contactStore: contactStore, groupMemberStore: groupMemberStore,
      groupInviteStore: groupInviteStore,
      mediatorDidRepository: mediatorDidRepository, mediatorDID: mediatorDID,
      log: NyxLog(.chat), forgetMarks: forgetMarks, followDevices: followDevices,
      groupMoves: groupMoves, chatMoves: chatMoves, readvertise: readvertise,
      backupOutdated: backupOutdated, rosterLock: rosterLock, settleAdmin: settleAdmin)
  }

  init(
    naviaRepository: any NaviaRepository, conversationStore: ConversationStore,
    messageStore: MessageStore, contactStore: ContactStore, groupMemberStore: GroupMemberStore,
    groupInviteStore: GroupInviteStore,
    mediatorDidRepository: any MediatorDidRepository, mediatorDID: String, log: NyxLog,
    forgetMarks: @escaping @Sendable (String) async -> Void = { _ in },
    followDevices: @escaping @Sendable (String, String, String, Data?) async throws -> Void = {
      _, _, _, _ in
    },
    groupMoves: (@Sendable () -> any GroupMoveLeave)? = nil,
    chatMoves: @escaping @Sendable () -> any ChatMoves = { NoChatMoves() },
    readvertise: @escaping @Sendable (String) -> Void = { _ in },
    backupOutdated: @escaping @Sendable () -> Void = {},
    rosterLock: AsyncLock = AsyncLock(),
    settleAdmin: @escaping @Sendable (String) async -> Void = { _ in }
  ) {
    self.settleAdmin = settleAdmin
    self.followDevices = followDevices
    self.chatMoves = chatMoves
    self.readvertise = readvertise
    self.backupOutdated = backupOutdated
    self.forgetMarks = forgetMarks
    self.groupMoves = groupMoves
    self.rosterLock = rosterLock
    self.naviaRepository = naviaRepository
    self.conversationStore = conversationStore
    self.messageStore = messageStore
    self.contactStore = contactStore
    self.groupMemberStore = groupMemberStore
    self.groupInviteStore = groupInviteStore
    self.mediatorDidRepository = mediatorDidRepository
    self.mediatorDID = mediatorDID
    self.log = log
  }

  public func applyDidRebind(messageJson: String) async throws {
    do {
      let message = try JSONObject(parsing: messageJson)
      guard InboundChannel.isRatchet(message) else { return drop("not inside the ratchet") }
      // The chat of a root moves under the root's own DID: a rebind that came through a device DID is not the root's
      guard message.optNonEmptyString("via") == nil else { return drop("through a device") }
      guard let oldDid = message.optNonEmptyString("from") else { return drop("no sender") }
      guard let ourDid = message.optJSONArray("to")?.optNonEmptyString(0) else {
        return drop("no recipient")
      }
      guard let rebind = DidRebindBody.decode(message.opt("body")) else { return drop("no body") }
      guard let newDid = rebind.did else { return drop("no did") }
      guard let bundle = rebind.bundle else { return drop("no whole bundle") }

      // Only a row an older version journaled carries no time
      let movedAt =
        InboundChannel.createdTime(of: message).map { $0 * 1_000 }
        ?? SystemClock().currentTimeMillis

      if let group = try await groupOf(member: oldDid) {
        return try await applyGroupMove(
          group, ourDid: ourDid, oldDid: oldDid, newDid: newDid, bundle: bundle,
          devices: rebind.devices)
      }
      // Read inside the lock: a move of ours that commits before it must be seen by the checks
      try await chatMoves().holdingMoves {
        guard let conversation = try await self.directChat(with: oldDid),
          conversation.status == .active,
          let own = conversation.participants.first(where: \.isCurrentUser)
        else { return self.drop("unknown chat") }
        try await self.applyChatMove(
          conversation, own: own, ourDid: ourDid, oldDid: oldDid, newDid: newDid, bundle: bundle,
          devices: rebind.devices, movedAt: movedAt)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch is JSONError {
      return drop("unreadable JSON")
    } catch {
      // Rethrown: the inbound journal keeps the frame PENDING and every step is safe to run again
      log.error("Exception while applying a did-rebind: \(errorTypeName(error))")
      throw error
    }
  }

  /// The peer of a direct chat moves to `newDid`. It runs while no move of ours starts, so a crossing
  /// it sees is one whose rebind went out, and the decision and the apply cannot be overtaken by a
  /// move that starts meanwhile.
  private func applyChatMove(
    _ conversation: Conversation, own: Participant, ourDid: String, oldDid: String, newDid: String,
    bundle: PeerBundle, devices: Data?, movedAt: Int64
  ) async throws {
    let ours = await chatMoves().unanswered(conversationId: conversation.id)
    // The contact applied our move and moved on before their answer reached us: the rebind comes
    // to our new DID
    let toOurNewDid =
      ours.map {
        KotlinText.equals($0.newDid, ourDid) && KotlinText.equals($0.oldDid, own.userId)
      } ?? false
    guard KotlinText.equals(own.userId, ourDid) || toOurNewDid else {
      return drop("unknown chat")
    }

    guard PeerDID.isWellFormed(newDid) else { return drop("bad did") }
    let isServer = try await isServerDid(newDid)
    let inUse = try await isInUse(newDid, besides: conversation.id)
    if KotlinText.equals(newDid, ourDid) || KotlinText.equals(newDid, oldDid)
      || KotlinText.equals(newDid, ours?.newDid) || isServer || inUse
    {
      return drop("did already in use")
    }
    // Both ends moved at once, and each rebind went out on the session the other one is dropping.
    // The end whose old DID sorts first keeps its move; the other takes this one, gives its own
    // up, and moves again later.
    let crossed = ours != nil && !toOurNewDid
    if crossed, KotlinText.precedes(ourDid, oldDid) { return drop("crossed our own move") }

    let superseded = OSAllocatedUnfairLock(initialState: false)
    let moved = await naviaRepository.rebindRatchetPeer(
      ourDid: ourDid, oldPeerDid: oldDid, newPeerDid: newDid, bundle: bundle,
      alongside: {
        // Read again: a delete or another rebind may have landed since the checks
        guard let current = try await self.directChat(with: oldDid),
          current.id == conversation.id, current.status == .active
        else {
          superseded.withLock { $0 = true }
          throw RebindSupersededError()
        }
        try await self.messageStore.rebindSender(
          conversationId: conversation.id, from: oldDid, to: newDid)
        try await self.rebindContact(conversation.id, to: newDid)
        try await self.rebindParticipant(current, to: newDid, movedAt: movedAt)
        try await self.groupInviteStore.repointPairwise(from: oldDid, to: newDid)
        // In the move: a list that cannot be kept or checked now leaves the chat where it was,
        // for the next run of the frame
        try await self.followDevices(ourDid, oldDid, newDid, devices)
      })
    guard case .success = moved else {
      if case .error(let error) = moved, error.cause is CancellationError {
        throw CancellationError()
      }
      try Task.checkCancellation()
      if superseded.withLock({ $0 }) { return drop("unknown chat") }
      if case .error(.validationError) = moved { return drop("bundle refused") }
      // A busy or full database says nothing of the frame: it is thrown as itself
      if case .error(let error) = moved, let refusal = databaseRefusal(in: error) { throw refusal }
      throw RatchetSessionNotStartedError()
    }
    backupOutdated()
    if crossed { await chatMoves().giveUp(conversationId: conversation.id) }
    // The peer's old DID is closed: no mark naming it is renewed
    await forgetMarks(oldDid)
    // The contact's `call_auth` is derived from both DIDs: ours is advertised again, or its ring to
    // the new DID is refused until our next connect
    readvertise(ourDid)
    log.info("A chat moved to a new DID")
  }

  /// A member of a group moves to `newDid`, the group DID of a mailbox. The checks are the chat's:
  /// inside the ratchet, `from` is a current member of an active group of ours other than us,
  /// `to[0]` is our DID there, and `newDid` is well formed and nobody's. The member's row moves to
  /// `newDid` and the old DID stays in the group as a tombstone (`GroupMemberLeftReason.moved`):
  /// the retired set that rosters, which are add-only, are checked against, so a member who has not
  /// heard of the move cannot bring the old DID back as a ghost. What the member sent, and what is
  /// queued for them, moves with the row.
  private func applyGroupMove(
    _ group: Conversation, ourDid: String, oldDid: String, newDid: String, bundle: PeerBundle,
    devices: Data?
  ) async throws {
    let moved = try await moveMember(
      group, ourDid: ourDid, oldDid: oldDid, newDid: newDid, bundle: bundle, devices: devices)
    // Outside the lock, which it takes itself: a leave that named the new DID before we knew it
    // hands the group on now
    if moved { await settleAdmin(group.id) }
  }

  /// - Returns: whether the member's row moved.
  private func moveMember(
    _ group: Conversation, ourDid: String, oldDid: String, newDid: String, bundle: PeerBundle,
    devices: Data?
  ) async throws -> Bool {
    try await rosterLock.withLock {
      guard group.status == .active,
        let member = try await groupMemberStore.getMember(groupId: group.id, groupDid: oldDid),
        !member.isSelf, member.leftAt == nil,
        try await addressesUs(groupId: group.id, did: ourDid)
      else { return refuse("unknown group member") }
      guard PeerDID.isWellFormed(newDid) else { return refuse("bad did") }
      let isServer = try await isServerDid(newDid)
      // A roster from a member who applied the move may have named the new DID first: the same
      // member, and the old row only becomes the tombstone
      let named = try await groupMemberStore.getMember(groupId: group.id, groupDid: newDid)
      let sameMember = named.map { $0.leftAt == nil && !$0.isSelf } ?? false
      let inUse = try await isInUse(newDid, besides: group.id, sameMember: sameMember)
      if newDid == ourDid || newDid == oldDid || isServer || inUse {
        return refuse("did already in use")
      }

      let moved = await naviaRepository.rebindRatchetPeer(
        ourDid: ourDid, oldPeerDid: oldDid, newPeerDid: newDid, bundle: bundle,
        alongside: {
          try await self.groupMemberStore.moveDid(
            groupId: group.id, from: oldDid, to: newDid, at: SystemClock().currentTimeMillis)
          try await self.messageStore.rebindSender(
            conversationId: group.id, from: oldDid, to: newDid)
          try await rebuildGroupParticipants(
            conversationStore: self.conversationStore, groupMemberStore: self.groupMemberStore,
            groupId: group.id, from: oldDid, to: newDid)
          // The old DID's marks are never renewed, on the main socket or anywhere
          await self.forgetMarks(oldDid)
          try await self.followDevices(ourDid, oldDid, newDid, devices)
        })
      guard case .success = moved else {
        if case .error(let error) = moved, error.cause is CancellationError {
          throw CancellationError()
        }
        try Task.checkCancellation()
        if case .error(.validationError) = moved { return refuse("bundle refused") }
        if case .error(let error) = moved, let refusal = databaseRefusal(in: error) {
          throw refusal
        }
        throw RatchetSessionNotStartedError()
      }
      backupOutdated()
      log.info("A group member moved to a new DID")
      return true
    }
  }

  private func refuse(_ why: StaticString) -> Bool {
    drop(why)
    return false
  }

  /// Whether a frame to `did` is for us in `groupId`: our group DID there, or either end of a move
  /// of ours that is under way or was just made.
  private func addressesUs(groupId: String, did: String) async throws -> Bool {
    if try await groupMemberStore.getOurGroupDid(groupId: groupId) == did { return true }
    return await groupMoves?().ownMoveEnds(groupId: groupId).contains(did) ?? false
  }

  /// The group with a current member of ours other than us named `memberDid`.
  private func groupOf(member memberDid: String) async throws -> Conversation? {
    let candidates = try await conversationStore.findAnyConversationCandidates(memberDid)
      .filter { $0.type == ConversationType.group.rawValue }
    guard let entity = ConversationMapper.firstWithParticipant(candidates, memberDid) else {
      return nil
    }
    return ConversationMapper.toDomainModel(entity)
  }

  private func drop(_ why: StaticString) {
    log.warning("A did-rebind was dropped: \(why)")
  }

  private func directChat(with peerDid: String) async throws -> Conversation? {
    let candidates = try await conversationStore.findPeerConversationCandidates(peerDid)
    guard let entity = ConversationMapper.firstWithParticipant(candidates, peerDid) else {
      return nil
    }
    let conversation = ConversationMapper.toDomainModel(entity)
    guard conversation.type == .direct,
      conversation.participants.contains(where: {
        !$0.isCurrentUser && KotlinText.equals($0.userId, peerDid)
      })
    else { return nil }
    return conversation
  }

  private func isServerDid(_ did: String) async throws -> Bool {
    if KotlinText.equals(did, mediatorDID) { return true }
    guard let own = try await mediatorDidRepository.getOwnMediatorDid() else { return false }
    return KotlinText.equals(did, own)
  }

  private func isInUse(_ did: String, besides conversationId: String, sameMember: Bool = false)
    async throws -> Bool
  {
    let collision = try await conversationStore.findAnyConversationCandidates(did)
      .filter { !KotlinText.equals($0.id, conversationId) }
      .contains { ConversationMapper.claimsDid($0, did) }
    if collision { return true }
    guard let row = try await groupMemberStore.findMemberByGroupDid(did) else { return false }
    return !(sameMember && row.groupId == conversationId && row.leftAt == nil)
  }

  private func rebindContact(_ conversationId: String, to newDid: String) async throws {
    guard var contact = try await contactStore.getContactById(conversationId) else { return }
    contact.did = newDid
    try await contactStore.updateContact(contact)
  }

  /// The contact is at `newDid`, and keeps the DID it left and the time of its move for the `init`
  /// of a device restored from a backup older than the move (`RatchetService.acceptInit`).
  private func rebindParticipant(
    _ conversation: Conversation, to newDid: String, movedAt: Int64
  ) async throws {
    let rebound = conversation.participants.map { participant in
      var participant = participant
      if !participant.isCurrentUser {
        participant.formerDid = participant.userId
        participant.formerUntil = movedAt
        participant.userId = newDid
      }
      return participant
    }
    try await conversationStore.updateParticipants(
      conversationId: conversation.id,
      participants: ConversationMapper.serializeParticipants(rebound))
  }
}
