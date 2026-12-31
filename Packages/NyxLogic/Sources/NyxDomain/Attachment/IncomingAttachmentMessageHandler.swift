import NyxFoundation
import NyxProtocol
import os

/// Stores a received `navia-media/1.0/attachment` descriptor (`docs/protocols/attachments.md`,
/// "Descriptor: `navia-media/1.0/attachment`"): nyx-android's `IncomingAttachmentMessageHandler`.
/// It follows `IncomingChatMessageHandler`, in this order:
///
/// 1. the type, matched exactly: every handler sees every frame, so anything else is the normal
///    case;
/// 2. the id, which has to meet `docs/protocols/whistles.md`, "Transport: one socket over Tor per
/// whistle", since it becomes the row's wire id;
/// 3. the sender: proven before the frame gets here, because Navia unpacks only a frame whose
///    sender it proved; `from` decides where the message is filed;
/// 4. the duplicate check: a redelivered descriptor, by sender and id, is stored already, and only
///    its receipt and download record go out again;
/// 5. the conversation `from` resolves to, the pairwise DID first and then a group member's group
///    DID, the way a text's does; `from` must be the peer there, never our own DID;
/// 6. the attachments protocol's validation, step 2 on the size the body had on the wire, which
/// only the inbound pipeline writes (`InboundBodySize`): a document without it is a raw frame and
/// is dropped;
/// 7. one transaction for the message row, the item rows and their previews
///    (`IncomingAttachmentRepository.storeDescriptor`), the caption in `content`, the thumbnails
///    stored as they arrived and never decoded here;
/// 8. the `delivered` receipt, after the rows and never before, queued for
///    `DeliveredReceiptQueue`'s next frame;
/// 9. then the hand-over to the downloads (`AttachmentTransferRepository.onDescriptorStored`),
///    which only enqueues.
///
/// The handler touches no network for a blob: the dispatch stage awaits every handler before it
/// ACKs, so a download here would stall all inbound traffic. It sends no frame itself: the receipt is
/// queued, and the queue sends it.
///
/// A stored descriptor is notified like a text of its conversation (`docs/protocols/push.md`, "What
/// a woken app does"): a whistle thread's as a whistle message, a contact's or a group's as a chat
/// message, and a muted conversation's not at all. Nothing in the notification says the message
/// carries media.
///
/// A descriptor that fails validation is dropped whole: the dispatch stage ACKs it like every
/// frame, nothing is stored and no receipt goes out. It is logged with a
/// fixed line and counted (`invalidDescriptorsDropped`); nothing of the frame reaches the log.
public final class IncomingAttachmentMessageHandler: Sendable {
  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository
  private let incomingAttachments: any IncomingAttachmentRepository
  private let transfers: any AttachmentTransferRepository
  private let incomingNotifier: any IncomingNotifier
  private let receipts: any DeliveredReceiptQueue
  private let pendingFrames: any PendingGroupFrameBuffer
  private let clock: any NyxClock
  private let log: NyxLog
  private let invalid = OSAllocatedUnfairLock(initialState: 0)

  public convenience init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    incomingAttachments: any IncomingAttachmentRepository,
    transfers: any AttachmentTransferRepository,
    incomingNotifier: any IncomingNotifier,
    receipts: any DeliveredReceiptQueue,
    pendingFrames: any PendingGroupFrameBuffer
  ) {
    self.init(
      messageRepository: messageRepository,
      groupRepository: groupRepository,
      incomingAttachments: incomingAttachments,
      transfers: transfers,
      incomingNotifier: incomingNotifier,
      receipts: receipts,
      pendingFrames: pendingFrames,
      clock: SystemClock(),
      log: NyxLog(.attachments))
  }

  init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    incomingAttachments: any IncomingAttachmentRepository,
    transfers: any AttachmentTransferRepository,
    incomingNotifier: any IncomingNotifier,
    receipts: any DeliveredReceiptQueue,
    pendingFrames: any PendingGroupFrameBuffer,
    clock: any NyxClock,
    log: NyxLog
  ) {
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
    self.incomingAttachments = incomingAttachments
    self.transfers = transfers
    self.incomingNotifier = incomingNotifier
    self.receipts = receipts
    self.pendingFrames = pendingFrames
    self.clock = clock
    self.log = log
  }

  /// How many descriptors this process dropped as invalid.
  public var invalidDescriptorsDropped: Int { invalid.withLock { $0 } }

  /// Handles one message from the WebSocket, as the handler document `message` carries it.
  ///
  /// A failure is logged and rethrown, so the inbound journal keeps the frame for a retry rather
  /// than ACKing a descriptor that was never stored. A frame that cannot be read returns without a
  /// throw: it can never succeed, and its ACK settles it.
  ///
  /// - Throws: `CancellationError`, which the WebSocket pipeline ends its stage on, and whatever
  ///   failed the work, which keeps the frame in the journal.
  public func handleMessage(_ message: String) async throws {
    do {
      let json = try JSONObject(parsing: message)
      guard json.optString("type", fallback: "").isSameText(as: DIDCommType.attachment.rawValue)
      else { return }

      let messageId = json.optString("id", fallback: "")
      let from = json.optString("from", fallback: "")
      // A frame of a linked device of the sender: its receipt goes to that device, the one that sent it
      let receiptTo = json.optNonEmptyString("via") ?? from
      if !MessageId.isValid(messageId) || from.isBlank {
        log.debug("Descriptor with a missing or malformed id or sender ignored")
        return
      }

      // A message is identified by its sender and the id the sender gave it, so a descriptor from
      // one sender never meets another sender's row, and both are stored. A descriptor already
      // stored under the pair is this one, replayed after a first run that died part way: its
      // receipt and its download record, which come after the rows, go out again and both are
      // idempotent.
      if let existing = try await messageRepository.findMessage(
        senderDid: from, wireId: messageId)
      {
        replayed(existing, receiptTo: receiptTo, wireId: messageId)
        return
      }

      guard
        let conversation = try await messageRepository.conversation(
          ofSender: from, groups: groupRepository)
      else {
        // A group member whose roster has not arrived yet: kept, and handled again once it does
        try await pendingFrames.hold(frame: message, from: from, wireId: messageId)
        return
      }
      guard let ourDid = try await groupRepository.ourDid(in: conversation),
        !ourDid.isSameText(as: from)
      else {
        log.debug("Descriptor with no usable sender relationship ignored")
        return
      }

      guard let body = json.optJSONObject("body"), let bodyBytes = InboundBodySize.of(json) else {
        dropInvalid()
        return
      }

      // The row's local id is ours; the frame's id is its wire id.
      let localId = WireLimits.newID()
      switch try await incomingAttachments.storeDescriptor(
        conversation: conversation, messageId: localId, wireId: messageId, senderDid: from,
        body: body, bodyBytes: bodyBytes,
        receivedAt: InboundReceivedAt.timestampOf(json, now: clock.currentTimeMillis))
      {
      case .invalid:
        dropInvalid()
        return
      case .duplicate:
        // Stored by a run that raced the lookup above: the same replay.
        if let existing = try await messageRepository.findMessage(
          senderDid: from, wireId: messageId)
        {
          replayed(existing, receiptTo: receiptTo, wireId: messageId)
        }
        return
      case .tombstoned:
        log.debug("Descriptor with a tombstone dropped")
        return
      case .stored:
        break
      }

      // Stored, so the user may hear of it, before the receipt; the notifier itself never throws.
      // Not when a delete for everyone already erased it, which can land between the write and here.
      let erasedMeanwhile =
        try await messageRepository.findMessage(senderDid: from, wireId: messageId)?.isDeleted
        ?? false
      if !conversation.isMuted && !erasedMeanwhile
        && !json.optBoolean(InboundMessageJson.fieldLate)
      {
        incomingNotifier.notifyIncoming(
          .of(type: conversation.type, isHidden: conversation.isHidden))
      }

      // After the rows and never before: the sender stops chasing a message once it is confirmed.
      // Queued, and sent with the other ids owed to this sender a few seconds later.
      receipts.enqueue(conversationId: conversation.id, senderDid: receiptTo, id: messageId)

      // Last of all, and only an enqueue: the downloads run outside the dispatch stage.
      transfers.onDescriptorStored(messageId: localId)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch is JSONError {
      // The same bytes read the same way on every run, so a retry cannot help: settled, and the
      // journal ACKs it. Fixed text only.
      log.debug("Unreadable descriptor ignored")
    } catch {
      // The type only: the message of a failure can carry identifiers. Rethrown: the journal keeps
      // the frame PENDING and sends no ACK, so it is handled again.
      log.error("Exception while handling a descriptor: \(errorTypeName(error))")
      throw error
    }
  }

  /// A descriptor already stored under its sender's id: its receipt is queued again and its
  /// download record goes out again, and no notification.
  private func replayed(_ stored: Message, receiptTo: String, wireId: String) {
    log.debug("Replayed descriptor already stored - receipt and download record only")
    receipts.enqueue(conversationId: stored.conversationId, senderDid: receiptTo, id: wireId)
    transfers.onDescriptorStored(messageId: stored.id)
  }

  private func dropInvalid() {
    invalid.withLock { $0 += 1 }
    log.debug("Invalid attachment descriptor dropped")
  }
}
