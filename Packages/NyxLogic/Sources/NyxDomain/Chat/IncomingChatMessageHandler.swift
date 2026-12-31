import NyxFoundation
import NyxProtocol

/// Stores the chat messages that arrive on the mediator WebSocket and updates their conversation.
///
/// Also queues the `delivered` receipt for what it stores (`docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet"), which `DeliveredReceiptQueue` holds a few seconds and sends with the
/// other ids owed to that sender. Only basic chat messages get one, because only they reach this
/// handler, and that is the whole policy: ACKs, receipts themselves, invites, group control frames
/// and the whistle accept/close are routed elsewhere and stay unacknowledged on purpose. Confirming
/// a receipt would loop between two clients forever, and none of the rest carry ids a peer tracks a
/// status against. The `auto_reply` and close-note rows are written by the whistle repository
/// rather than here, so the same structure excludes them: both ids belong to a handshake frame the
/// gateway already knows arrived.
///
/// `from` decides which conversation the row is filed in and whose name it is shown under. It is
/// the sender Navia proved: unpack returns a message only when an authcrypt layer proves its
/// `from`, so a frame whose sender is not proven never gets here, and nothing is stored, the unread
/// count stays as it was, and no receipt goes out for it.
///
/// A stored message goes to `IncomingNotifier` by its conversation's kind
/// (`docs/protocols/push.md`, "What a woken app does"): a whistle's as a whistle message, a
/// contact's or a group's as a chat message; both show "New message". A muted conversation notifies
/// nobody, the same as its advertise without the `message` wake. The notifier shows it only while
/// the app is not in the foreground, which is how a message stored over a socket that stays open in
/// the background (decision B) reaches the user.
public final class IncomingChatMessageHandler: Sendable {
  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository
  private let incomingNotifier: any IncomingNotifier
  private let receipts: any DeliveredReceiptQueue
  private let pendingFrames: any PendingGroupFrameBuffer
  private let clock: any NyxClock
  private let resendParked: (@Sendable () async -> Void)?
  private let log: NyxLog

  /// `resendParked` sends again the messages parked for want of a payment token: a message from
  /// the contact pays for the way back.
  public convenience init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    incomingNotifier: any IncomingNotifier,
    receipts: any DeliveredReceiptQueue,
    pendingFrames: any PendingGroupFrameBuffer,
    resendParked: (@Sendable () async -> Void)? = nil
  ) {
    self.init(
      messageRepository: messageRepository,
      groupRepository: groupRepository,
      incomingNotifier: incomingNotifier,
      receipts: receipts,
      pendingFrames: pendingFrames,
      resendParked: resendParked,
      clock: SystemClock(),
      log: NyxLog(.chat))
  }

  init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    incomingNotifier: any IncomingNotifier,
    receipts: any DeliveredReceiptQueue,
    pendingFrames: any PendingGroupFrameBuffer,
    resendParked: (@Sendable () async -> Void)? = nil,
    clock: any NyxClock,
    log: NyxLog
  ) {
    self.resendParked = resendParked
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
    self.incomingNotifier = incomingNotifier
    self.receipts = receipts
    self.pendingFrames = pendingFrames
    self.clock = clock
    self.log = log
  }

  /// Handles one message from the WebSocket, as the handler document `message` carries it.
  ///
  /// A failure is logged and rethrown, so the inbound journal keeps the frame for a retry rather
  /// than ACKing a message that was never stored. A frame that is not a chat message, that cannot
  /// be read or that fails a check returns without a throw: it can never succeed, and its ACK
  /// settles it.
  ///
  /// - Throws: `CancellationError`, which the WebSocket pipeline ends its stage on, and whatever
  ///   failed the work, which keeps the frame in the journal.
  public func handleMessage(_ message: String) async throws {
    do {
      let messageJson = try JSONObject(parsing: message)
      let messageType = messageJson.optString("type", fallback: "")

      // Not a chat message: skipped silently.
      guard messageType.isSameText(as: DIDCommType.basicMessage.rawValue) else { return }

      let messageId = messageJson.optString("id", fallback: "")
      let from = messageJson.optString("from", fallback: "")
      // A frame of a linked device of the sender: its receipt goes to that device, the one that sent it
      let receiptTo = messageJson.optNonEmptyString("via") ?? from
      let bodyContent = messageJson.optString("body", fallback: "")
      // When the mediator took it from the sender, so a message that waited while this device was
      // offline sits where it was sent; the arrival time when there is none
      let timestamp = InboundReceivedAt.timestampOf(messageJson, now: clock.currentTimeMillis)

      // The id becomes this row's wire id, so it has to meet `docs/protocols/whistles.md`,
      // "Transport: one socket over Tor per whistle" like it does on the organisation gateway. The
      // WebSocket dispatch already drops a message whose id does not; this covers a raw frame that
      // reaches the handler past that gate, and treats such an id like a missing one.
      if !MessageId.isValid(messageId) || from.isBlank {
        log.error("Invalid message: missing or malformed required fields")
        return
      }

      // A replayed message has to add nothing a second time. The journal replays a frame whose
      // first run died part way, and bumping the conversation timestamp and unread count again
      // resurfaces a conversation the user has already read. A message is identified by its sender
      // and the id the sender gave it: two members of a group may pick the same id, and both
      // messages are stored. What is stored under this pair is this message, replayed, and only
      // its receipt, which the first run may not have sent, goes out again (the sender's
      // compare-and-set takes it once).
      if let existing = try await messageRepository.findMessage(
        senderDid: from, wireId: messageId)
      {
        replayed(existing, receiptTo: receiptTo, wireId: messageId)
        return
      }

      guard let conversation = try await resolveConversation(from) else {
        // A group member whose roster has not arrived yet: kept, and handled again once it does
        try await pendingFrames.hold(frame: message, from: from, wireId: messageId)
        return
      }
      let conversationId = conversation.id

      // A message this device deleted or let expire stays gone when its sender sends it again (a
      // resend after a ratchet reset): no row, no unread, no notification, no receipt.
      if try await messageRepository.isTombstoned(senderDid: from, wireId: messageId) {
        log.debug("Message with a tombstone dropped")
        return
      }

      // senderId is the DID the message came from: a pairwise DID for a 1:1 chat, a member's
      // group DID for a group. Either way it matches a participant on the conversation, which is
      // how the UI resolves it to a name.
      //
      // A reply's body is an object holding the text and the quote; a plain body comes back as it
      // arrived (`ReplyToCodec.splitBody`). Whistle threads come through here as well, and no
      // link preview or timer is read in one: the splitter drops them and keeps the text.
      let split = ReplyToCodec.splitBody(
        bodyContent, isWhistle: conversation.type == .whistle, isGroup: conversation.type == .group)
      // What no composer sends, dropped as an edit or a caption over its limit is
      if MessageText.isOverReceivedBudget(split.text) {
        log.warning("Message over the chat text budget dropped")
        return
      }
      var incomingMessage = Message.createTextMessage(
        conversationId: conversationId, senderId: from, content: split.text, clock: clock)
      incomingMessage.replyTo = split.replyTo
      incomingMessage.linkPreview = split.linkPreview
      incomingMessage.mentions = split.mentions
      // The message's own lifetime; its clock starts when the chat is read
      incomingMessage.ttlSecs = split.timer.flatMap { $0.secs > 0 ? $0.secs : nil }
      // The row keeps the random local id `createTextMessage` mints; the frame's id is its wire
      // id, which only has to be unique per sender.
      incomingMessage.wireId = messageId
      incomingMessage.timestamp = timestamp
      incomingMessage.status = .delivered

      // Stores the row, bumps the conversation timestamp and increments unread. Inbound handlers
      // run one at a time, yet the chat screen resets the same counter concurrently with this
      // receive path, so the repository increments it in a single UPDATE rather than a
      // read-then-write.
      //
      // The pair is checked again inside that transaction, so a frame that raced the lookup above
      // is a replay too: a receipt, and no notification for what is not new.
      //
      // A timer the message carries is also the sender's view of the chat's setting, which the
      // repository adopts in the same transaction when it supersedes ours.
      let saved: IncomingSave
      if let timer = split.timer {
        saved = try await messageRepository.saveIncomingMessage(incomingMessage, timer: timer)
      } else {
        saved = try await messageRepository.saveIncomingMessage(incomingMessage)
      }
      if !saved.stored {
        replayed(incomingMessage, receiptTo: receiptTo, wireId: messageId)
        return
      }

      // Stored, so the user may hear of it, before the receipt; the notifier itself never throws.
      // Not when a delete for everyone already erased it, which can land between the write and here.
      let erasedMeanwhile =
        try await messageRepository.findMessage(senderDid: from, wireId: messageId)?.isDeleted
        ?? false
      // A mute is absolute: not even a mention of us notifies through it
      if !conversation.isMuted && !erasedMeanwhile
        && !messageJson.optBoolean(InboundMessageJson.fieldLate)
      {
        incomingNotifier.notifyIncoming(
          .of(type: conversation.type, isHidden: conversation.isHidden))
      }

      // Confirms the message to its sender, after the write and never before: the sender stops
      // chasing a message once it is confirmed. The receipt is queued, not sent: the queue holds
      // it a few seconds and sends every id owed to this sender in this conversation as one
      // frame, so the frame is not an instant echo of the delivery. That is a queue in memory, and
      // a receipt lost with the process, or to a socket drop, is not resent unless the sender
      // repeats the frame, which queues it again above.
      receipts.enqueue(conversationId: conversationId, senderDid: receiptTo, id: messageId)
      if let resendParked { Task { await resendParked() } }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch is JSONError {
      // The same bytes read the same way on every run, so a retry cannot help: settled, and the
      // journal ACKs it. Fixed text only.
      log.debug("Unreadable chat message ignored")
    } catch {
      // Rethrown: the journal keeps the frame PENDING and sends no ACK, so it is handled again.
      log.error("Exception during message receive: \(errorTypeName(error))")
      throw error
    }
  }

  /// A message already stored under its sender's id: only its receipt is queued again, and no
  /// notification.
  private func replayed(_ stored: Message, receiptTo: String, wireId: String) {
    log.debug("Replayed message already stored - receipt only")
    receipts.enqueue(conversationId: stored.conversationId, senderDid: receiptTo, id: wireId)
  }

  /// The conversation a message from the sender DID `from` belongs in.
  ///
  /// A 1:1 message arrives from the pairwise DID recorded on a DIRECT conversation. A group message
  /// arrives from a member's group DID, which appears on no conversation's participant list until
  /// the roster is known, so the member table is the authority there, through
  /// `GroupRepository.findGroupIdByMemberDid`, which never resolves our own group DID. Group
  /// conversation ids and protocol group ids are the same value, so the group id points straight
  /// at the conversation.
  private func resolveConversation(_ from: String) async throws -> Conversation? {
    if let direct = try await messageRepository.findConversationByParticipantDid(from) {
      return direct
    }

    guard let groupId = try await groupRepository.findGroupIdByMemberDid(from) else { return nil }

    // A member row with no conversation behind it means the group was never created locally;
    // filing the message against a missing conversation would violate the FK and lose it.
    guard let group = try await messageRepository.getConversationById(groupId) else {
      log.error("Group member has no local conversation")
      return nil
    }

    log.debug("Routed message to group conversation via member DID")
    return group
  }
}
