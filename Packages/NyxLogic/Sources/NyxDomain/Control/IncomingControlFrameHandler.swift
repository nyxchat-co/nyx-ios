import NyxCallProtocol
import NyxFoundation
import NyxProtocol

/// One control frame, read: what a `chat-timer`, `reaction`, `pin`, `message-edit`, `message-delete`,
/// `contact-confirm`, `contact-merge`, `profile` or `group-info` body holds once it passes its codec.
enum ControlFrame: Sendable {
  case chatTimer(ChatTimer)
  case reaction(ReactionBody)
  case pin(PinBody)
  case messageEdit(MessageEditBody)
  case messageDelete(MessageDeleteBody)
  case contactConfirm(ContactConfirmBody)
  case contactMerge(ContactMergeBody)
  case profile(ProfileFrame)
  case groupInfo(ProfileFrame)
  case gcallStart(GroupCallStartBody)
  case gcallEnd(GroupCallEndBody)
  case gcallRingKey(GroupRingKeyBody)
  case gcallRingKeyDevice(GroupRingKeyBody)

  /// The frame of `type` that `body` holds, or nil when the frame is to be dropped.
  static func read(_ type: DIDCommType, _ body: JSONValue?) -> ControlFrame? {
    switch type {
    case .chatTimer: ChatTimerCodec.ofFrame(body).map(ControlFrame.chatTimer)
    case .reaction: ReactionBody.decode(body).map(ControlFrame.reaction)
    case .pin: PinBody.decode(body).map(ControlFrame.pin)
    case .messageEdit: MessageEditBody.decode(body).map(ControlFrame.messageEdit)
    case .messageDelete: MessageDeleteBody.decode(body).map(ControlFrame.messageDelete)
    case .contactConfirm: ContactConfirmBody.decode(body).map(ControlFrame.contactConfirm)
    case .contactMerge: ContactMergeBody.decode(body).map(ControlFrame.contactMerge)
    case .profile: ProfileCodec.parseProfile(body).map(ControlFrame.profile)
    case .groupInfo: ProfileCodec.parseGroupInfo(body).map(ControlFrame.groupInfo)
    case .gcallStart: GroupCallStartBody.decode(body).map(ControlFrame.gcallStart)
    case .gcallEnd: GroupCallEndBody.decode(body).map(ControlFrame.gcallEnd)
    case .gcallRingKey: GroupRingKeyBody.decode(body).map(ControlFrame.gcallRingKey)
    case .gcallRingKeyDevice: GroupRingKeyBody.decode(body).map(ControlFrame.gcallRingKeyDevice)
    default: nil
    }
  }

  /// The name its log lines give the frame.
  static func name(of type: DIDCommType) -> String {
    switch type {
    case .chatTimer: "chat-timer"
    case .reaction: "reaction"
    case .pin: "pin"
    case .messageEdit: "message-edit"
    case .messageDelete: "message-delete"
    case .contactConfirm: "contact-confirm"
    case .contactMerge: "contact-merge"
    case .profile: "profile"
    case .groupInfo: "group-info"
    case .gcallStart: "gcall-start"
    case .gcallEnd: "gcall-end"
    case .gcallRingKey: "gcall-ring-key"
    case .gcallRingKeyDevice: "gcall-ring-key-device"
    default: "control frame"
    }
  }
}

/// The one handler the inbound pipeline registers for the control frames: `chat-timer`,
/// `reaction`, `pin`, `message-edit`, `message-delete`, `chat-delete`, `contact-confirm`, `profile`
/// and `group-info` (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet").
/// nyx-android's `IncomingControlFrameHandler` and the handlers it calls, in one type but for the
/// `chat-delete`, which `IncomingChatDeleteHandler` settles: every handler sees every frame, so a
/// frame of any other type returns at once.
///
/// What it settles is what Android's handlers settle. The sender is proven before the frame gets
/// here, and `ControlFrameSender` makes it a party of one direct or group conversation: a whistle
/// thread, a note, our own DID and a DID no conversation knows resolve to nothing and the frame
/// changes nothing; `contact-confirm` is for a direct chat only. An unreadable body is dropped, and
/// so is a body that is not JSON, since the same bytes read the same way on every run and a retry
/// cannot help: the journal settles and ACKs it. A failure of the lookups is rethrown, so the
/// journal keeps the frame PENDING, sends no ACK and runs it again.
///
/// A `chat-timer` is adopted when it supersedes the chat's stored setting, with its system line,
/// in one transaction (`MessageControlRepository.applyChatTimer`); a replay finds the stored one
/// equal and changes nothing. The system line is drawn at the time the mediator delivered the
/// frame, when the pipeline wrote one into it, so a change that waited for the device lands where
/// it happened in the chat and not at the bottom.
///
/// A `profile` is the sender's new name: in a direct chat it replaces the contact's own, with a
/// system line, and in a group the member's, with none (`applyPeerName`, `applyMemberName`). A
/// `group-info` is the group's new name, taken only from the creator this device recorded and only
/// for the group it names (`applyGroupName`). Both apply only above the stored revision. A
/// `group-info` that arrives while the creator is not recorded yet, or from a sender the roster does
/// not name yet, is parked in the `PendingGroupFrameBuffer` and handled again once a roster has been
/// applied.
///
/// A `reaction`, a `pin` and a `message-edit` are applied to the message they name, or parked until
/// it arrives (`applyReaction`, `applyPin`, `applyEdit`). A `contact-confirm` goes to
/// `ContactVerificationRepository.applyContactConfirm`, which checks its proof against the codes
/// this device still shows and never exported: the one that scanned a code tells the one that
/// displayed it that it read the code in person, which verifies the chat the frame arrives in. With
/// no such code (a replay of an old one, a wrong nonce) nothing changes. A `contact-merge` goes to
/// `applyContactMerge`: the old chat it arrives in folds in the new chat it names.
///
/// A `message-delete` goes to `MessageDeletionRepository.applyDelete`: the targets are the messages
/// stored under the proven sender and each id, so only the author deletes, and only in the chat the
/// sender resolves to. An id not stored yet gets a tombstone, and a replay changes nothing.
///
/// A reaction that applies, from someone else, to a message of ours (the target's sender is our DID
/// in the chat), in a chat that is neither muted nor hidden, posts the fixed `reaction`
/// notification; the removal of one takes it back. Nothing else here notifies, and the handler does
/// no hint, receipt, unread or conversation-timestamp change.
public final class IncomingControlFrameHandler: Sendable {
  private let sender: ControlFrameSender
  private let repository: any MessageControlRepository
  private let verification: any ContactVerificationRepository
  private let deletion: any MessageDeletionRepository
  private let chatDelete: IncomingChatDeleteHandler
  private let didRebind: IncomingDidRebindHandler?
  private let devices: IncomingDevicesHandler?
  private let spare: IncomingSpareHandler?
  private let sync: IncomingSyncHandler?
  private let pendingFrames: (any PendingGroupFrameBuffer)?
  private let clock: any NyxClock
  private let incomingNotifier: (any IncomingNotifier)?
  private let notificationsClearer: (any IncomingNotificationsClearer)?
  private let groupCalls: (any GroupCallInbox)?
  private let ringKeys: (any GroupRingKeyInbox)?
  private let log: NyxLog

  public convenience init(
    sender: ControlFrameSender, repository: any MessageControlRepository,
    verification: any ContactVerificationRepository, deletion: any MessageDeletionRepository,
    messages: any MessageRepository, clock: any NyxClock,
    incomingNotifier: (any IncomingNotifier)? = nil,
    notificationsClearer: (any IncomingNotificationsClearer)? = nil,
    didRebind: IncomingDidRebindHandler? = nil, groupCalls: (any GroupCallInbox)? = nil,
    ringKeys: (any GroupRingKeyInbox)? = nil, devices: IncomingDevicesHandler? = nil,
    spare: IncomingSpareHandler? = nil,
    sync: IncomingSyncHandler? = nil, pendingFrames: (any PendingGroupFrameBuffer)? = nil
  ) {
    self.init(
      sender: sender, repository: repository, verification: verification, deletion: deletion,
      chatDelete: IncomingChatDeleteHandler(sender: sender, messages: messages, deletion: deletion),
      clock: clock, incomingNotifier: incomingNotifier, notificationsClearer: notificationsClearer,
      didRebind: didRebind, groupCalls: groupCalls, ringKeys: ringKeys, devices: devices,
      spare: spare, sync: sync, pendingFrames: pendingFrames, log: NyxLog(.chat))
  }

  init(
    sender: ControlFrameSender, repository: any MessageControlRepository,
    verification: any ContactVerificationRepository, deletion: any MessageDeletionRepository,
    chatDelete: IncomingChatDeleteHandler, clock: any NyxClock,
    incomingNotifier: (any IncomingNotifier)? = nil,
    notificationsClearer: (any IncomingNotificationsClearer)? = nil,
    didRebind: IncomingDidRebindHandler? = nil, groupCalls: (any GroupCallInbox)? = nil,
    ringKeys: (any GroupRingKeyInbox)? = nil, devices: IncomingDevicesHandler? = nil,
    spare: IncomingSpareHandler? = nil,
    sync: IncomingSyncHandler? = nil, pendingFrames: (any PendingGroupFrameBuffer)? = nil,
    log: NyxLog
  ) {
    self.pendingFrames = pendingFrames
    self.devices = devices
    self.spare = spare
    self.sync = sync
    self.groupCalls = groupCalls
    self.ringKeys = ringKeys
    self.incomingNotifier = incomingNotifier
    self.notificationsClearer = notificationsClearer
    self.sender = sender
    self.repository = repository
    self.verification = verification
    self.deletion = deletion
    self.chatDelete = chatDelete
    self.didRebind = didRebind
    self.clock = clock
    self.log = log
  }

  /// Handles one message from the WebSocket, as the handler document `message` carries it. A
  /// `chat-delete` is taken by `IncomingChatDeleteHandler` first; every other type is settled here.
  ///
  /// - Throws: `CancellationError`, and what the sender lookups throw, which the journal runs
  ///   again; every other failure is logged and settled.
  public func handleMessage(_ message: String) async throws {
    try await chatDelete.handleMessage(message)
    try await didRebind?.handleMessage(message)
    try await devices?.handleMessage(message)
    try await spare?.handleMessage(message)
    try await sync?.handleMessage(message)
    var name = "control frame"
    do {
      let json = try JSONObject(parsing: message)
      let wireType = json.optString("type", fallback: "")
      guard let type = Self.controlType(of: wireType) else { return }
      name = ControlFrame.name(of: type)

      let from = json.optString("from", fallback: "")
      if from.isBlank {
        log.debug("A \(name) with no sender DID ignored")
        return
      }
      guard let frame = ControlFrame.read(type, json.opt("body")) else {
        log.debug("Unreadable \(name) dropped")
        return
      }
      let wireId = json.optString("id", fallback: "")
      let resolvedSender = try await sender.resolve(from)
      if resolvedSender == nil, type == .groupInfo, !wireId.isBlank, let pendingFrames {
        // A member whose roster has not arrived yet
        try await pendingFrames.hold(frame: message, from: from, wireId: wireId)
        return
      }
      guard let resolved = resolvedSender,
        (type != .contactConfirm && type != .contactMerge)
          || resolved.conversation.type == .direct
      else {
        log.debug("A \(name) from a sender that is not a party of a chat it may reach ignored")
        return
      }
      let outcome: String
      switch frame {
      case .chatTimer(let timer):
        let changed = try await repository.applyChatTimer(
          conversationId: resolved.conversation.id, byDid: from, timer: timer,
          receivedAt: InboundReceivedAt.timestampOf(json, now: clock.currentTimeMillis))
        outcome = changed ? "adopted" : "changed nothing"
      case .reaction(let reaction):
        let applied = try await repository.applyReaction(
          conversationId: resolved.conversation.id, reactorDid: from, body: reaction,
          payload: payload(of: json))
        if applied == .applied && !json.optBoolean(InboundMessageJson.fieldLate) {
          notifyReaction(reaction, resolved)
        }
        outcome = applied.rawValue
      case .pin(let pin):
        outcome = try await repository.applyPin(
          conversationId: resolved.conversation.id, actorDid: from, body: pin,
          payload: payload(of: json)
        ).rawValue
      case .messageEdit(let edit):
        outcome = try await repository.applyEdit(
          conversationId: resolved.conversation.id, authorDid: from, body: edit,
          payload: payload(of: json)
        ).rawValue
      case .messageDelete(let body):
        let result = try await deletion.applyDelete(
          conversationId: resolved.conversation.id, authorDid: from, wireIds: body.ids)
        outcome = "erased \(result.erased), tombstoned \(result.tombstoned)"
      case .profile(let profile):
        var applied = false
        if let name = profile.name {
          applied =
            switch resolved.conversation.type {
            case .direct:
              try await repository.applyPeerName(
                conversationId: resolved.conversation.id, peerDid: from, name: name,
                receivedAt: InboundReceivedAt.timestampOf(json, now: clock.currentTimeMillis))
            default:
              try await repository.applyMemberName(
                groupId: resolved.conversation.id, memberDid: from, name: name)
            }
        }
        // A group member's picture is never taken: only a contact's is shown
        if let avatar = profile.avatar, resolved.conversation.type == .direct {
          let adopted = try await repository.applyPeerAvatar(
            conversationId: resolved.conversation.id, peerDid: from, avatar: avatar)
          applied = applied || adopted
        }
        outcome = applied ? "adopted" : "changed nothing"
      case .groupInfo(let info):
        guard resolved.conversation.type == .group,
          KotlinText.equals(resolved.conversation.id, info.groupId ?? "")
        else {
          log.debug("A group-info from a sender that is not a member of the group it names ignored")
          return
        }
        if !wireId.isBlank, let pendingFrames,
          !(try await repository.hasGroupCreator(groupId: resolved.conversation.id))
        {
          try await pendingFrames.hold(frame: message, from: from, wireId: wireId)
          return
        }
        let receivedAt = InboundReceivedAt.timestampOf(json, now: clock.currentTimeMillis)
        var applied = false
        if let name = info.name {
          applied = try await repository.applyGroupName(
            groupId: resolved.conversation.id, byDid: from, name: name, receivedAt: receivedAt)
        }
        if let avatar = info.avatar {
          let adopted = try await repository.applyGroupAvatar(
            groupId: resolved.conversation.id, byDid: from, avatar: avatar, receivedAt: receivedAt)
          applied = applied || adopted
        }
        outcome = applied ? "adopted" : "changed nothing"
      case .gcallStart(let start):
        guard resolved.conversation.type == .group,
          KotlinText.equals(resolved.conversation.id, start.groupId)
        else {
          log.debug("A gcall-start for a group the sender is not a member of ignored")
          return
        }
        let recorded =
          try await groupCalls?.applyStart(
            start, from: from, conversation: resolved.conversation,
            receivedAt: InboundReceivedAt.timestampOf(json, now: clock.currentTimeMillis)) ?? false
        try await sync?.callStart(message, newCall: recorded)
        outcome = recorded ? "recorded a call" : "recorded nothing"
      case .gcallEnd(let end):
        guard resolved.conversation.type == .group,
          KotlinText.equals(resolved.conversation.id, end.groupId)
        else {
          log.debug("A gcall-end for a group the sender is not a member of ignored")
          return
        }
        let ended =
          try await groupCalls?.applyEnd(end, from: from, at: clock.currentTimeMillis) ?? false
        outcome = ended ? "ended a call" : "ended nothing"
      case .gcallRingKey(let ringKey), .gcallRingKeyDevice(let ringKey):
        guard resolved.conversation.type == .group,
          KotlinText.equals(resolved.conversation.id, ringKey.groupId)
        else {
          log.debug("A \(name) for a group the sender is not a member of ignored")
          return
        }
        // Only a main device sends the plain type: from a linked one it would replace the key of
        // the member's own phone. A linked one's is filed under the device it came from
        let via = json.optString(InboundMessageJson.fieldVia, fallback: "")
        var linked = false
        if case .gcallRingKeyDevice = frame { linked = true }
        guard linked != via.isBlank else {
          log.debug("A \(name) from the wrong kind of device dropped")
          return
        }
        let taken = try await ringKeys?.applyRingKey(ringKey, from: linked ? via : from) ?? false
        outcome = taken ? "took a ring key" : "took nothing"
      case .contactConfirm(let confirm):
        let applied = try await verification.applyContactConfirm(
          conversationId: resolved.conversation.id, peerDid: from, ourDid: resolved.ourDid,
          proof: confirm.proof)
        outcome = applied ? "verified a contact" : "matched no code"
      case .contactMerge(let merge):
        let applied = try await verification.applyContactMerge(
          conversationId: resolved.conversation.id, peerDid: from, ourDid: resolved.ourDid,
          merge: merge)
        outcome = applied ? "folded a chat" : "folded nothing"
      }
      log.debug("A \(name) \(outcome)")
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch is JSONError {
      log.debug("Unreadable \(name) ignored")
    } catch {
      // The type only: the message of a failure can carry identifiers. Rethrown: the journal keeps
      // the frame PENDING and sends no ACK, so it is handled again.
      log.error("Exception while handling a \(name): \(errorTypeName(error))")
      throw error
    }
  }

  private func notifyReaction(_ reaction: ReactionBody, _ resolved: ControlFrameSender.Resolved) {
    guard KotlinText.equals(reaction.targetSender, resolved.ourDid) else { return }
    if reaction.emoji == nil {
      notificationsClearer?.clearIncoming([.reaction])
    } else if !resolved.conversation.isMuted && !resolved.conversation.isHidden {
      incomingNotifier?.notifyIncoming(.reaction)
    }
  }

  /// The body of the frame `json`, as a parked op keeps it. Never empty: the frame read.
  private func payload(of json: JSONObject) -> String {
    json.optJSONObject("body")?.serialized() ?? ""
  }

  /// The control type `wireType` is, compared by code units; nil for any other type.
  private static func controlType(of wireType: String) -> DIDCommType? {
    [
      DIDCommType.chatTimer, .reaction, .pin, .messageEdit, .messageDelete, .contactConfirm,
      .contactMerge, .profile, .groupInfo, .gcallStart, .gcallEnd, .gcallRingKey,
      .gcallRingKeyDevice,
    ]
    .first { wireType.isSameText(as: $0.rawValue) }
  }
}
