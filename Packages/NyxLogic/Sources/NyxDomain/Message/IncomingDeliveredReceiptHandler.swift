import NyxFoundation
import NyxProtocol

/// Applies `delivered` receipts to our own outbound messages (`docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet").
///
/// The mirror image of the receipt `IncomingChatMessageHandler` sends: a peer that has stored our
/// message answers with `https://didcomm.org/navia/1.0/delivered` and `body.ids`, and each matching
/// row moves `SENDING`/`SENT → DELIVERED`, or `FAILED → DELIVERED` in a direct or whistle
/// conversation.
///
/// There is no read receipt in this system, by design: `DELIVERED` is as far as a status ever
/// travels off this device.
///
/// ## What a receipt is allowed to do
///
/// Routing is not authorisation. The mediator will forward a `delivered` frame from any DID that
/// knows ours, and a receipt flips the status of our own message, which only the peer that stored
/// the message may do. So the sender comes first: `from` is a plaintext DIDComm header chosen by
/// whoever built the frame, and Navia proves it: its unpack returns a message only when `from` is
/// the DID of the key the frame was authenticated with and the frame is tied to us, so a receipt
/// whose sender is not proven never reaches this handler. Then three things are checked before a single row moves:
///
/// 1. `from` has to resolve to a conversation: a pairwise/whistle participant DID, or a group
///    member's group DID. A stranger's DID resolves to nothing and the receipt moves nothing (it is
///    held in memory, see below).
/// 2. The message named by each id has to belong to *that* conversation. Otherwise a peer we do
///    chat with could confirm messages from a conversation they are not in, given the id.
/// 3. The message has to be ours. A receipt names a message its sender received from us, so each
///    id is looked up as the wire id of a message *we* sent, under the DID we speak as in that
///    conversation (`MessageRepository.findMessage(senderDid:wireId:)`). An id is unique per
///    sender, so an inbound message may carry the same wire id as one of ours, and it is never the
///    one a receipt means: confirming an inbound message is meaningless and would repaint
///    somebody else's row.
///
/// With `from` proven, checks 1 and 2 hold a peer to its own conversation. Ids are UUID v4
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"), so a sender holds
/// ids only from conversations it is genuinely in, and check 2 rejects an id from any conversation
/// but the one `from` resolves to. That unguessability stays as a second layer behind the proven
/// sender. Keep ids random: a scheme that makes them sequential or derivable leaves the flag as the
/// only guard.
///
/// `SENDING` and `SENT` move. A receipt can land while the send path is still working on the row (a
/// group fan-out still packing for later members, or the gap between the socket write and the
/// status write), and the send path settles only from `SENDING` by compare-and-set, so it leaves a
/// `DELIVERED` row as it found it.
///
/// `FAILED` moves too in a direct or whistle conversation, because an attempt can be marked failed
/// after its frame has left the device: a send cancelled between the socket write and the settle,
/// or a row recovered after a process death. The receipt is credible for the same reasons as any
/// other: checks 1 to 3 hold, and a frame that never left the device carries an id nobody else
/// holds, so no receipt can name it. In a group, `FAILED` stays for the outbox: one member's
/// receipt says nothing about the members whose copies never left, and the replay reaches them
/// under the same id while the members who already hold it de-duplicate.
///
/// In a group the receipt also settles the confirming member's own copy
/// (`MessageRepository.markRecipientDelivered`, `docs/protocols/groups.md`, "Reliability"),
/// whatever the message's status: from `FAILED` too, since the frame clearly arrived, and also on a
/// message another member confirmed first. The outbox then owes that member nothing.
///
/// `DELIVERED`/`READ` are terminal, which is also what makes the group rule ("the first member to
/// confirm wins") fall out for free rather than needing a counter.
///
/// ## A receipt that arrives before its whistle accept
///
/// An operator's browser sends the receipt for a whistle's first message from the per-thread DID,
/// once it has stored the message, which the source sends after the accept that introduces that
/// DID. Redelivery through a stale socket at the mediator can still bring the receipt first, while
/// the whistle is `PENDING` and the thread DID resolves to nothing.
/// A receipt with usable ids whose `from` resolves to nothing is therefore held in
/// `DeferredReceipts` under that DID, and the whistle handler calls `replayDeferred` once the
/// accept has been handled. The replay resolves `from` afresh and runs checks 1 to 3 again, so a
/// held receipt moves exactly what it would have moved had it arrived after the accept, and a
/// stranger's held receipt keeps resolving to nothing until the holder evicts it.
///
/// DIDs, conversation ids and message ids are compared by their code units, as Android compares
/// them.
public final class IncomingDeliveredReceiptHandler: Sendable {
  /// Upper bound on ids honoured from one receipt.
  static let maxIds = DeliveredBody.maxIds

  /// What a receipt moves in any conversation.
  static let deliverable: Set<MessageStatus> = [.sending, .sent]

  /// What a receipt moves where its sender is the message's only recipient.
  static let deliverableSingleRecipient: Set<MessageStatus> = deliverable.union([.failed])

  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository
  private let deferredReceipts: DeferredReceipts
  private let log: NyxLog

  public convenience init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    deferredReceipts: DeferredReceipts
  ) {
    self.init(
      messageRepository: messageRepository,
      groupRepository: groupRepository,
      deferredReceipts: deferredReceipts,
      log: NyxLog(.chat))
  }

  init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    deferredReceipts: DeferredReceipts,
    log: NyxLog
  ) {
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
    self.deferredReceipts = deferredReceipts
    self.log = log
  }

  /// Handles one message from the WebSocket, as the handler document `message` carries it.
  ///
  /// Logs and returns for a frame that cannot be used. A failure to apply a receipt is rethrown,
  /// with the ids it took from the holder put back, so the inbound journal keeps the frame
  /// `PENDING` and runs it again; the move is a compare-and-set, so a second run changes nothing.
  ///
  /// - Throws: `CancellationError`, since the handler runs on the WebSocket and swallowing a
  ///   cancellation here would keep the task alive past the disconnect that caused it, and
  ///   whatever failed the work.
  public func handleMessage(_ message: String) async throws {
    // Ids taken from the holder for this receipt's sender; put back if a failure interrupts.
    var heldFrom = ""
    var heldInFlight: [String] = []
    do {
      let json = try JSONObject(parsing: message)
      guard json.optString("type", fallback: "").isSameText(as: DIDCommType.delivered.rawValue)
      else {
        // Exact match. Every handler sees every frame, so anything else is the normal case and
        // not an error.
        return
      }

      let from = json.optString("from", fallback: "")
      if from.isBlank {
        log.debug("Receipt with no sender DID ignored")
        return
      }

      let ids = readIds(json)
      if ids.isEmpty {
        log.debug("Receipt with no usable ids ignored")
        return
      }

      guard
        let conversation = try await messageRepository.conversation(
          ofSender: from, groups: groupRepository)
      else {
        // A DID nothing on this device talks to yet. Nothing moves now: a status flips only for a
        // sender that resolves. The ids are held under the DID, because a whistle's thread DID
        // reads exactly like this until its accept lands, and redelivery can bring the receipt
        // first. The replay after the accept runs every check again.
        deferredReceipts.defer(from, ids: ids)
        log.debug(
          "Receipt from \(LogRedaction.redact(from)) matches no conversation - ignored, "
            + "\(ids.count) id(s) held for a later accept")
        return
      }

      // A sender that resolves also settles what was held for it: a replay that a failure
      // interrupted put its ids back, and this receipt, from the same DID, is their trigger.
      heldFrom = from
      heldInFlight = deferredReceipts.take(from)
      let toApply = distinctTexts(ids + heldInFlight)

      // The device of the sender that held the message: its own copy is the one the receipt settles
      let via = json.optNonEmptyString("via")
      guard let confirmed = try await applyToConversation(from, conversation, toApply, via: via)
      else {
        // No DID of ours on the conversation, or a receipt claiming to come from us. The held ids
        // can apply no better than the live ones, so they go too.
        heldInFlight = []
        log.debug("Receipt with no usable sender relationship - ignored")
        return
      }
      heldInFlight = []

      // A count only: message ids and DIDs are the metadata this app protects.
      log.debug("Delivered receipt moved \(confirmed) of \(toApply.count) id(s) to DELIVERED")
    } catch let cancellation as CancellationError {
      if !heldInFlight.isEmpty { deferredReceipts.defer(heldFrom, ids: heldInFlight) }
      throw cancellation
    } catch is JSONError {
      // The same bytes read the same way on every run, so a retry cannot help: settled, and the
      // journal ACKs it. Fixed text only.
      if !heldInFlight.isEmpty { deferredReceipts.defer(heldFrom, ids: heldInFlight) }
      log.debug("Unreadable delivered receipt ignored")
    } catch {
      if !heldInFlight.isEmpty { deferredReceipts.defer(heldFrom, ids: heldInFlight) }
      // No identifiers: the type is the most this may say about a frame that failed to parse.
      // Rethrown: the journal keeps the frame PENDING and sends no ACK, so it is handled again.
      log.error("Exception while handling a delivered receipt: \(errorTypeName(error))")
      throw error
    }
  }

  /// Applies the receipts held for `from` now that something may have bound that DID, and returns
  /// how many rows moved to `DELIVERED`.
  ///
  /// The whistle handler calls this after every accept, with the accept's `from`. The accept is
  /// only the trigger: `from` is resolved here afresh, through the same lookup and checks a live
  /// receipt meets, so the held ids move only when the repository really did bind that DID. Ids
  /// whose DID still resolves to nothing go back to the holder, and so do ids a failure
  /// interrupted, which is rethrown: the whistle accept that triggered the replay fails with it,
  /// and the inbound journal runs the accept again, which is this replay again. A second
  /// application is harmless, because the move is a compare-and-set and `DELIVERED` is terminal.
  ///
  /// - Throws: `CancellationError`, and whatever failed the work, with the ids kept for the next
  ///   receipt from this DID.
  public func replayDeferred(_ from: String) async throws -> Int {
    let ids = deferredReceipts.take(from)
    if ids.isEmpty { return 0 }

    do {
      guard
        let conversation = try await messageRepository.conversation(
          ofSender: from, groups: groupRepository)
      else {
        deferredReceipts.defer(from, ids: ids)
        log.debug("Held receipt still matches no conversation - \(ids.count) id(s) kept")
        return 0
      }

      guard let confirmed = try await applyToConversation(from, conversation, ids) else {
        log.debug("Held receipt with no usable sender relationship - ignored")
        return 0
      }

      // A count only, as for a live receipt.
      log.debug("Held receipt moved \(confirmed) of \(ids.count) id(s) to DELIVERED")
      return confirmed
    } catch let cancellation as CancellationError {
      deferredReceipts.defer(from, ids: ids)
      throw cancellation
    } catch {
      deferredReceipts.defer(from, ids: ids)
      // Rethrown: the whistle accept that triggered the replay fails with it, and the journal
      // handles it again.
      log.error("Exception while applying held delivered receipts: \(errorTypeName(error))")
      throw error
    }
  }

  /// Applies `ids`, wire ids of messages we sent, from `from` to `conversation`, checks 2 and 3 per
  /// id.
  ///
  /// - Returns: How many rows moved, or nil when the conversation has no DID of ours or `from` is
  ///   that DID, which leaves the whole receipt without a sender relationship to act on.
  private func applyToConversation(
    _ from: String, _ conversation: Conversation, _ ids: [String], via: String? = nil
  ) async throws -> Int? {
    // The member lookup never resolves our own group DID (its contract); this guard covers it
    // either way, and a direct conversation too.
    guard let ourDid = try await groupRepository.ourDid(in: conversation),
      !ourDid.isSameText(as: from)
    else {
      return nil
    }

    let deliverable = Self.deliverable(in: conversation.type)
    // In a group, `from` is the member whose copy the receipt confirms, or the device of that member
    // it came through. In a direct chat only a linked device has a copy of its own.
    let recipientDid = conversation.type == .group || via != nil ? (via ?? from) : nil
    var confirmed = 0
    for id in ids {
      if try await applyReceipt(
        messageId: id,
        conversationId: conversation.id,
        ourDid: ourDid,
        deliverable: deliverable,
        recipientDid: recipientDid)
      {
        confirmed += 1
      }
    }
    return confirmed
  }

  /// Moves one message from a status in `deliverable` to `DELIVERED` (`SENDING`/`SENT`, plus
  /// `FAILED` outside groups), or leaves it exactly as it was. In a group, `recipientDid`'s copy of
  /// it moves to `DELIVERED` first, whatever the message's status.
  ///
  /// - Returns: Whether the message's row actually moved.
  private func applyReceipt(
    messageId: String,
    conversationId: String,
    ourDid: String,
    deliverable: Set<MessageStatus>,
    recipientDid: String?
  ) async throws -> Bool {
    // Unknown ids are ignored (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet").
    // A receipt for a message this device never had is the ordinary outcome of a reinstall, not an
    // error. The id is the wire id of a message we sent: an inbound row that carries the same id is
    // another sender's, and the lookup never returns it.
    guard
      let message = try await messageRepository.findMessage(senderDid: ourDid, wireId: messageId)
    else {
      return false
    }

    // The receipt only carries authority over the channel it arrived on.
    if !message.conversationId.isSameText(as: conversationId) { return false }

    // The member's own copy, before the status pre-filter: a FAILED copy is settled even when the
    // message is FAILED, and a member who confirms after the first one still leaves the outbox's
    // list of who is owed a replay.
    if let recipientDid {
      _ = try await messageRepository.markRecipientDelivered(
        messageId: message.id, recipientDid: recipientDid)
    }

    // SENDING and SENT are the statuses a receipt may move, and FAILED outside groups; a group's
    // FAILED row stays for the outbox. DELIVERED and READ are already at or past the target, which
    // is exactly how the first member of a group to confirm wins and the rest no-op. The move
    // itself is a compare-and-set whose from-set the repository picks from the stored
    // conversation type (the group set when that type is unknown), so the pre-filter here only
    // saves a round trip, and the database decides a status that changed since the read above.
    if !deliverable.contains(message.status) { return false }

    return try await messageRepository.markDelivered(messageId: message.id)
  }

  /// The statuses a receipt may move in a conversation of `type`.
  ///
  /// A direct or whistle message has a single recipient, so that recipient's receipt settles it
  /// even from `FAILED`. A group message goes to every member, and a `FAILED` one is still owed to
  /// the members whose copies never left, so the outbox keeps it.
  private static func deliverable(in type: ConversationType) -> Set<MessageStatus> {
    switch type {
    case .direct, .whistle: deliverableSingleRecipient
    case .group: deliverable
    // Nothing of a note is ever sent, so no receipt can move one
    case .noteToSelf: []
    }
  }

  /// Reads `body.ids`: the ids that meet `docs/protocols/whistles.md`, "Transport: one socket over
  /// Tor per whistle", capped and de-duplicated.
  ///
  /// The protocol filter runs first and the cap second, the order the organisation gateway's
  /// `parse_ids` reads a receipt in. Only an id inside the protocol can name a stored message, so
  /// an id outside it is skipped without a lookup and spends none of the cap, and the rest of the
  /// receipt still applies.
  ///
  /// The cap is the only thing standing between a hostile peer and an unbounded run of database
  /// lookups on the receive path: the frame is already decrypted and authenticated as coming from
  /// *some* DID by the time it arrives here, which says nothing about its size.
  private func readIds(_ json: JSONObject) -> [String] {
    guard let body = json.optJSONObject("body"), let ids = body.optJSONArray("ids") else {
      return []
    }

    // One past the cap, so an oversized receipt can be told apart without reading all of it.
    var valid: [String] = []
    for index in 0..<ids.count {
      let id = ids.optString(index)
      guard MessageId.isValid(id) else { continue }
      valid.append(id)
      if valid.count > Self.maxIds { break }
    }

    if valid.count > Self.maxIds {
      log.debug(
        "Receipt carried more than \(Self.maxIds) valid ids - applying the first \(Self.maxIds)")
    }

    return distinctTexts(Array(valid.prefix(Self.maxIds)))
  }
}
