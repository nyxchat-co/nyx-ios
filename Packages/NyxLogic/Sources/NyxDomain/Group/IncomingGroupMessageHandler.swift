import NyxFoundation
import NyxProtocol

/// Handles the group DIDComm messages that arrive on the mediator WebSocket: nyx-android's
/// `IncomingGroupMessageHandler`.
///
/// Processes:
/// - group-invite: stored as an incoming invite for the user to accept or reject; one to a group we
/// are already in is answered at once from our group DID there (`docs/protocols/groups.md`,
/// "Creating and joining")
/// - group-invite-accept: validates the nonce, adds the member and delivers the queued member list;
///   an accept from a member the group already lists only settles the invite
/// - group-members: updates the local member list of the group
/// - group-leave: marks the sender as a member who left the group
/// - group-remove: marks the member it names as removed, or closes the group when it names us; only
///   from the group's creator (`docs/protocols/groups.md`, "Leaving and removal")
///
/// Every type is idempotent under the inbound journal's replay, which runs a frame again when its
/// first run died part way, and after a restore, when the journal is empty and an old frame is
/// delivered again: the repository decides each from the state in the database (an invite already
/// stored, an accept whose invite is no longer pending, a roster that changes nothing, a member who
/// already left, a removal of one already gone), so a second run changes nothing. A failure the
/// repository reports as a `GroupFailure` is its refusal, which no retry changes, and is logged;
/// any other (a database error) is rethrown, so the journal keeps the frame for a retry.
///
/// Everything this class reads comes off the wire, so it parses and validates only. Deciding what
/// the local database should look like is `GroupRepository`'s job, including which of two
/// competing display names to trust.
///
/// `from` is the sender Navia proved: unpack returns a message only when an authcrypt layer proves
/// its `from`, so no handler checks it. The roster decides who may
/// post in the group. An invite's `from` is the pairwise DID the repository looks the inviter up by
/// and names the invite after. An accept's `from` becomes the new member's group DID, or the group
/// DID the contact we invited is linked to, and the nonce it has to match only proves the frame's
/// author saw our invite, not that `from` is theirs. The optional `invitee` in both bodies is the
/// pairwise DID the invite was addressed to, and the accepter's echo of it; the repository decides
/// what it binds. A leave's `from` is the member it removes from the group. A removal's `from` has
/// to be the group's creator, as our own member record names it, and a refusal's who invited us; the
/// repository checks that.
///
/// The repository's writes answer an `AppResult` and do not throw, so the handler checks for
/// cancellation after each of them: a stage the inbound pipeline is stopping sees its
/// `CancellationError` there, and rethrows a failure that is not a refusal.
public final class IncomingGroupMessageHandler: Sendable {
  /// The DIDComm message types of the group protocol.
  static let groupTypes: [DIDCommType] = [
    .groupInvite, .groupInviteAccept, .groupMembers, .groupLeave, .groupRemove, .groupRefused,
  ]

  private let groupRepository: any GroupRepository
  private let pendingFrames: any PendingGroupFrameBuffer
  private let messageDeletion: any MessageDeletionRepository
  private let clock: any NyxClock
  private let retryParked: (@Sendable () async -> Void)?
  private let flushGroupQueue: (@Sendable (String) async -> Void)?
  private let log: NyxLog

  /// `retryParked` replays the group frames parked for want of a payment token: a group frame
  /// from a member is the sign that the way back may be paid for now.
  public convenience init(
    groupRepository: any GroupRepository, pendingFrames: any PendingGroupFrameBuffer,
    messageDeletion: any MessageDeletionRepository,
    retryParked: (@Sendable () async -> Void)? = nil,
    flushGroupQueue: (@Sendable (String) async -> Void)? = nil
  ) {
    self.init(
      groupRepository: groupRepository, pendingFrames: pendingFrames,
      messageDeletion: messageDeletion, retryParked: retryParked, flushGroupQueue: flushGroupQueue,
      clock: SystemClock(),
      log: NyxLog(.groups))
  }

  init(
    groupRepository: any GroupRepository, pendingFrames: any PendingGroupFrameBuffer,
    messageDeletion: any MessageDeletionRepository,
    retryParked: (@Sendable () async -> Void)? = nil,
    flushGroupQueue: (@Sendable (String) async -> Void)? = nil, clock: any NyxClock,
    log: NyxLog
  ) {
    self.retryParked = retryParked
    self.flushGroupQueue = flushGroupQueue
    self.groupRepository = groupRepository
    self.pendingFrames = pendingFrames
    self.messageDeletion = messageDeletion
    self.clock = clock
    self.log = log
  }

  /// Whether `messageType` is a group message type this handler handles.
  public func isGroupMessage(_ messageType: String) -> Bool {
    Self.groupType(of: messageType) != nil
  }

  /// Handles one message from the WebSocket.
  ///
  /// - Returns: true when it was a group message, and false when it was not or it could not be
  ///   read.
  /// - Throws: `CancellationError`, which travels up untouched as in every other inbound handler
  ///   (the ordered inbound pipeline that awaits this call decides whether its stage is stopping),
  ///   and any failure that is not a refusal and not unreadable bytes, which the inbound journal
  ///   answers by keeping the frame PENDING with no ACK.
  public func handleMessage(_ message: String) async throws -> Bool {
    do {
      let messageJson = try JSONObject(parsing: message)
      let messageType = messageJson.optString("type", fallback: "")

      switch Self.groupType(of: messageType) {
      case .groupInvite: try await handleGroupInvite(messageJson)
      case .groupInviteAccept: try await handleGroupInviteAccept(messageJson)
      case .groupMembers: try await handleGroupMembers(messageJson)
      case .groupLeave: try await handleGroupLeave(messageJson)
      case .groupRemove: try await handleGroupRemove(messageJson)
      case .groupRefused: try await handleGroupRefused(messageJson)
      default: return false  // Not a group message.
      }
      if let retryParked { Task { await retryParked() } }
      return true
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch is JSONError {
      // The same bytes read the same way on every run, so a retry cannot help: settled, and the
      // journal ACKs it. Fixed text only.
      log.debug("Unreadable group message ignored")
      return false
    } catch {
      log.error("Exception handling group message: \(errorTypeName(error))")
      throw error
    }
  }

  /// Handles a group-invite: stores it as a pending incoming invite for the user to accept or
  /// reject.
  private func handleGroupInvite(_ messageJson: JSONObject) async throws {
    log.info("Received group-invite message")

    let from = messageJson.optString("from", fallback: "")
    guard let body = messageJson.optJSONObject("body") else { return }

    let groupId = body.optString("group_id", fallback: "")
    let inviterGroupDid = body.optString("did", fallback: "")
    let nonce = body.optString("nonce", fallback: "")
    let groupName = DisplayNameSanitizer.cut(body.optString("group_name", fallback: ""))
    let inviterName = DisplayNameSanitizer.cut(body.optString("inviter_name", fallback: ""))
    // Optional: an inviter on an older client names nobody.
    let invitee = Self.nonBlank(body.optString("invitee", fallback: ""))
    // Optional: an inviter on an older client, or one who does not know who created the group,
    // names no creator; the roster of the inviter can name it later.
    let adminDid = Self.nonBlank(body.optString("admin_did", fallback: ""))
    // The inviter's keys for the Olm session our accept starts
    let bundle = PeerBundle.decode(rk: body["rk"])

    if groupId.isBlank || inviterGroupDid.isBlank || nonce.isBlank || bundle == nil {
      log.error("Invalid group-invite: missing required fields")
      return
    }

    // `from` is the inviter's pairwise DID: the channel we already have a chat on. The name in the
    // body is only a fallback: the repository prefers the name we know them by from that DIRECT
    // conversation, which is not attacker-controlled.
    let invite = IncomingGroupInvite(
      groupId: groupId,
      inviterGroupDid: inviterGroupDid,
      inviterPairwiseDid: from,
      inviterName: inviterName,
      nonce: nonce,
      receivedAt: clock.currentTimeMillis,
      groupName: groupName,
      inviteePairwiseDid: invitee,
      adminDid: adminDid,
      bundle: bundle,
      // Optional, and read as a message's is, with a bound on the revision it seeds: a timer that
      // cannot be read is no timer, never a refusal
      timer: ChatTimerCodec.ofInvite(body["timer"]))

    let result = await groupRepository.storeIncomingInvite(invite)
    try Task.checkCancellation()
    if let failure = result.failure {
      log.error("Failed to store group invite: \(errorTypeName(failure))")
      try Self.retryUnlessRefused(failure)
    } else {
      // Storing the invite is the notification: it lands in the pending-invites stream behind
      // GetPendingGroupInvitesUseCase, which is what drives the invite prompt. Success also covers
      // an invite the repository dropped (a duplicate, a stranger, a group DID already in use) or
      // stored as accepted and answered (one to a group we are already in), so this line claims
      // no outcome; the repository logs which.
      log.info("Group invite processed")
    }
  }

  /// Handles a group-invite-accept.
  ///
  /// Validates the nonce and adds the new member. The repository queues the updated roster for
  /// every other member in the same transaction, and `GroupRepository.broadcastMemberList` then
  /// delivers that queue. Whatever cannot go out now stays queued for the reconnect sweep, so the
  /// accept is finished either way. Only counts reach the log.
  ///
  /// An accept from a group DID the group already lists comes from a device that joined through
  /// someone else and answered our invite from the DID it has (`docs/protocols/groups.md`,
  /// "Creating and joining"). The repository settles the invite and nothing more, and no roster
  /// goes out: the group has not changed.
  private func handleGroupInviteAccept(_ messageJson: JSONObject) async throws {
    log.info("Received group-invite-accept message")

    let from = messageJson.optString("from", fallback: "")  // The accepter's group DID.
    guard let body = messageJson.optJSONObject("body") else { return }

    let groupId = body.optString("group_id", fallback: "")
    let nonce = body.optString("nonce", fallback: "")
    let accepterName = DisplayNameSanitizer.cut(body.optString("name", fallback: ""))
    // Optional: the accepter's pairwise DID with us, which an older client leaves out.
    let invitee = Self.nonBlank(body.optString("invitee", fallback: ""))

    if groupId.isBlank || nonce.isBlank || from.isBlank {
      log.error("Invalid group-invite-accept: missing required fields")
      return
    }

    // Validates that we sent an invite with this nonce. An early filter only: markInviteAccepted
    // checks the invite and the accepter's DID again inside the transaction that records the
    // accept, so what it writes never rests on this read alone.
    guard
      let originalInvite = try await groupRepository.validateInviteAccept(
        nonce: nonce, groupId: groupId)
    else {
      log.error("Invalid accept: no matching pending invite found")
      // A repeat of an accept that was applied: the run that applied it may have stopped before it
      // released the frames, and the release leaves a sender the roster does not name alone.
      try await pendingFrames.release(groupId: groupId)
      return
    }

    log.debug("Valid accept from \(LogRedaction.redact(from))")

    // Marks the invite accepted and adds the member.
    let result = await groupRepository.markInviteAccepted(
      nonce: nonce,
      accepterGroupDid: from,
      accepterName: accepterName.isBlank ? originalInvite.contactName : accepterName,
      accepterPairwiseDid: invitee, receivedAt: receivedAt(of: messageJson))
    try Task.checkCancellation()

    guard let outcome = result.value else {
      log.error("Failed to process accept: \(result.failure.map(errorTypeName) ?? "null")")
      try Self.retryUnlessRefused(result.failure)
      return
    }
    if outcome == .alreadyMember {
      log.info("Invite settled by a member the group already lists; no roster to send")
      // The accept now ties that member to an invite that was out before what the group held
      await flushGroupQueue?(groupId)
      try await pendingFrames.release(groupId: groupId)
      return
    }

    log.info("Member added, broadcasting updated member list")
    let broadcast = await groupRepository.broadcastMemberList(groupId: groupId)
    try Task.checkCancellation()
    if let fanOut = broadcast.value {
      if fanOut.isComplete {
        log.info("Roster sent to \(fanOut.sent) member(s)")
      } else {
        log.warning(
          "Roster sent to \(fanOut.sent) member(s); \(fanOut.queued) queued for the next connection"
        )
      }
    } else if let failure = broadcast.failure {
      // The type only: an error's message can carry identifiers.
      log.error("Roster broadcast failed: \(errorTypeName(failure))")
    }
    // What we wrote while no invitee had joined goes out now, before anything that can throw: a
    // run of this accept again finds it answered and would not get here
    await flushGroupQueue?(groupId)
    // Messages of the member this accept just added, which arrived ahead of it
    try await pendingFrames.release(groupId: groupId)
  }

  /// Handles a group-members message.
  ///
  /// The body carries `group_id` because the sender's DID alone is not enough to route the update:
  /// a member list can arrive from a peer whose group DID we have not recorded yet (they joined
  /// through someone else), and that is exactly the case the list is meant to fix.
  ///
  /// Routing is not authorisation, though. "Who may send the roster" (`docs/protocols/groups.md`)
  /// has three conditions: we hold our own member record for the group and the sender is a known
  /// member of it other than us, which the repository checks, and the sender is proven, which
  /// Navia's unpack guarantees: it returns a message only when its sender is.
  /// The member list our main device sent the group, as the handler document of a `sync` item: the
  /// main device alone learns who took its invites.
  public func handleOwnMembers(_ document: String) async throws {
    try await handleGroupMembers(JSONObject(parsing: document), own: true)
  }

  private func handleGroupMembers(_ messageJson: JSONObject, own: Bool = false) async throws {
    log.info("Received group-members message")

    let from = messageJson.optString("from", fallback: "")  // The sender's group DID.
    guard let body = messageJson.optJSONObject("body") else { return }
    let groupId = body.optString("group_id", fallback: "")
    guard let membersArray = body.optJSONArray("members") else { return }

    if groupId.isBlank || from.isBlank {
      log.error("Invalid group-members: missing group_id or sender")
      return
    }

    if membersArray.isEmpty {
      log.debug("Empty members list, skipping")
      return
    }

    var members: [GroupMember] = []
    for index in membersArray.indices {
      guard let memberJson = membersArray.optJSONObject(index) else { continue }
      let name = DisplayNameSanitizer.cut(memberJson.optString("name", fallback: ""))
      let did = memberJson.optString("did", fallback: "")
      // The group's creator (`docs/protocols/groups.md`, "Leaving and removal"); only a literal
      // true counts.
      let isAdmin = memberJson.opt("admin") == .bool(true)

      // A nameless member is still a member: the UI falls back to the DID tail. A member with no
      // DID is unroutable and gets dropped.
      if !did.isBlank {
        members.append(GroupMember(name: name, groupDid: did, isAdmin: isAdmin))
      }
    }

    if members.isEmpty {
      log.debug("No valid members parsed")
      return
    }

    log.info("Received \(members.count) member(s) in update")

    // The repository decides whether this sender is allowed to rewrite the roster; the sender's
    // DID has to travel with the list for it to make that call.
    let result = await groupRepository.updateGroupMembers(
      groupId: groupId, senderGroupDid: from, members: members,
      receivedAt: receivedAt(of: messageJson), own: own)
    try Task.checkCancellation()
    if let failure = result.failure {
      log.error("Failed to update group members: \(errorTypeName(failure))")
      try Self.retryUnlessRefused(failure)
    } else {
      log.info("Group members updated")
      // Messages of members this roster just added, which arrived ahead of it
      try await pendingFrames.release(groupId: groupId)
    }
  }

  /// Handles a group-leave (`docs/protocols/groups.md`, "Leaving and removal").
  ///
  /// Accepted under three conditions: the sender is proven, which Navia's unpack guarantees; we hold
  /// our own member record for `group_id`, and `from` is a current member of that group and not
  /// one of our own group DIDs, which `GroupRepository.recordMemberLeft` checks in the transaction
  /// that writes. No other authorisation is needed, because a member removes only themselves.
  /// With `"erase": true` the member's own messages in the group are erased first
  /// (`MessageDeletionRepository.applyDeleteAllFrom(conversationId:authorDid:)`), and nobody
  /// else's. Without the first condition any member could remove any other, for good.
  ///
  /// Every drop logs fixed text only: no DID, group id or name.
  private func handleGroupLeave(_ messageJson: JSONObject) async throws {
    log.info("Received group-leave message")

    let from = messageJson.optString("from", fallback: "")  // The leaving member's group DID.
    guard let leave = GroupLeaveBody.decode(messageJson.opt("body")), !from.isBlank else {
      log.error("Invalid group-leave: missing group_id or sender")
      return
    }
    let groupId = leave.groupId

    // The messages go first, so a crash between the two steps is repaired by the redelivered
    // frame. Only a current member of this very group has any to erase.
    if leave.erase,
      try await groupRepository.findGroupIdByMemberDid(from) == groupId
    {
      _ = try await messageDeletion.applyDeleteAllFrom(conversationId: groupId, authorDid: from)
    }

    // Only the leaver's own phone names the next admin: a copy from a linked device of theirs
    // carries `via` and names nobody
    let viaDevice = messageJson.has(InboundMessageJson.fieldVia)
    let successor = !viaDevice && InboundChannel.isRatchet(messageJson) ? leave.admin : nil

    let result = await groupRepository.recordMemberLeft(
      groupId: groupId, memberGroupDid: from, receivedAt: receivedAt(of: messageJson),
      successorDid: successor, fromLinkedDevice: viaDevice)
    try Task.checkCancellation()
    if let outcome = result.value {
      switch outcome {
      case .left: log.info("Member left the group")
      case .alreadyLeft: log.debug("group-leave from a member who already left; nothing changed")
      case .notOurGroup: log.warning("group-leave for a group we are not a member of ignored")
      case .unknownMember:
        log.warning("group-leave from a sender who is not a member of the group ignored")
      case .ourOwnDid: log.warning("group-leave from one of our own group DIDs ignored")
      }
    } else if let failure = result.failure {
      // The type only: an error's message can carry identifiers.
      log.error("Failed to record group-leave: \(errorTypeName(failure))")
      try Self.retryUnlessRefused(failure)
    }
  }

  /// Handles a group-refused (`docs/protocols/groups.md`, "A refused accept"): the sender says it
  /// did not take us into the group. Whether that closes the group is the repository's to decide.
  private func handleGroupRefused(_ messageJson: JSONObject) async throws {
    log.info("Received group-refused message")

    let from = messageJson.optString("from", fallback: "")
    guard let refusal = GroupLeaveBody.decode(messageJson.opt("body")), !from.isBlank else {
      log.error("Invalid group-refused: missing group_id or sender")
      return
    }

    let result = await groupRepository.recordInviteRefused(
      groupId: refusal.groupId, senderGroupDid: from)
    try Task.checkCancellation()
    if let closed = result.value {
      if closed {
        log.info("We were not taken into the group; it is closed")
      } else {
        log.warning("group-refused that closes nothing ignored")
      }
    } else if let failure = result.failure {
      // The type only: an error's message can carry identifiers.
      log.error("Failed to record group-refused: \(errorTypeName(failure))")
      try Self.retryUnlessRefused(failure)
    }
  }

  /// Handles a group-remove (`docs/protocols/groups.md`, "Leaving and removal").
  ///
  /// Accepted under these conditions: the sender is proven, which Navia's unpack guarantees; we hold
  /// our own member record for `group_id`, `from` is the group's creator as that record names it
  /// and has not left, and `did` is not the creator, which `GroupRepository.recordMemberRemoved`
  /// checks in the transaction that writes. Only the creator may remove a member, so without the
  /// first two any member could remove any other, for good. A removal that names us closes the
  /// group here, and our `group-leave` answers it: to every member but the one who removed us
  /// when it arrived live, and only to the members who joined through us when it is taken late.
  /// While we do not know who created the group, the repository keeps the removal and decides
  /// once a roster names the creator.
  ///
  /// Every drop logs fixed text only: no DID, group id or name.
  private func handleGroupRemove(_ messageJson: JSONObject) async throws {
    log.info("Received group-remove message")

    let from = messageJson.optString("from", fallback: "")  // The creator's group DID.
    let body = messageJson.optJSONObject("body")
    let groupId = body?.optString("group_id", fallback: "") ?? ""
    // The removed member's group DID.
    let removedDid = body?.optString("did", fallback: "") ?? ""

    if groupId.isBlank || from.isBlank || removedDid.isBlank {
      log.error("Invalid group-remove: missing group_id, member or sender")
      return
    }

    let result = await groupRepository.recordMemberRemoved(
      groupId: groupId, senderGroupDid: from, removedGroupDid: removedDid,
      receivedAt: receivedAt(of: messageJson), left: body?.optBoolean("left") ?? false,
      deliveredAt: InboundReceivedAt.of(messageJson))
    try Task.checkCancellation()
    if let outcome = result.value {
      switch outcome {
      case .removed: log.info("Member removed from the group")
      case .removedUnknown: log.info("A member we did not know yet recorded as removed")
      case .removedUs: log.info("The group's creator removed us; the group is closed")
      case .pendingCreator: log.info("group-remove kept until a roster names the group's creator")
      case .alreadyGone: log.debug("group-remove for a member who already left; nothing changed")
      case .notOurGroup: log.warning("group-remove for a group we are not a member of ignored")
      case .notCreator:
        log.warning("group-remove from a sender who is not the group's creator ignored")
      case .namesCreator: log.warning("group-remove naming the group's creator ignored")
      case .didInUse:
        log.warning("group-remove naming a DID held elsewhere on this device ignored")
      case .ourOwnDid: log.warning("group-remove from one of our own group DIDs ignored")
      }
    } else if let failure = result.failure {
      // The type only: an error's message can carry identifiers.
      log.error("Failed to record group-remove: \(errorTypeName(failure))")
      try Self.retryUnlessRefused(failure)
    }
  }

  /// Throws `failure` unless it is the repository's own refusal (a `GroupFailure`) or absent: a
  /// refusal is the same on every run, while any other failure (a database error) may clear, so
  /// the inbound journal must keep the frame.
  private static func retryUnlessRefused(_ failure: AppError?) throws {
    guard let failure else { return }
    if failure.cause is GroupFailure { return }
    throw failure
  }

  /// The group type `messageType` names, compared by UTF-16 code units as Kotlin's `when` does.
  private static func groupType(of messageType: String) -> DIDCommType? {
    groupTypes.first { messageType.isSameText(as: $0.rawValue) }
  }

  /// When the mediator received `messageJson`, which times the system line a membership change
  /// writes, never later than now.
  private func receivedAt(of messageJson: JSONObject) -> Int64 {
    InboundReceivedAt.timestampOf(messageJson, now: clock.currentTimeMillis)
  }

  /// `text`, or nil when it is blank: Kotlin's `takeIf { it.isNotBlank() }`.

  private static func nonBlank(_ text: String) -> String? {
    text.isBlank ? nil : text
  }
}
