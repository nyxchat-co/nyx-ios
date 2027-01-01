import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// What the control frames and the messages that carry a timer do to the database, over the stores
/// of one transaction: nyx-android's `MessageControlOps`, the parts the disappearing-messages
/// setting, reactions and edits need. Every function runs in the caller's transaction and touches
/// only the columns it names, so a status moved by a receipt, a counter moved by another frame or
/// an unread bump that lands meanwhile stays.
///
/// Ordering is last-writer-wins on the sender's counter `at`: an equal or older counter changes
/// nothing, which makes a frame the journal runs again a no-op.
enum MessageControlOps {
  /// How long a parked op waits for its message, matching the journal's retention window: 31 days.
  static let parkedRetentionMs: Int64 = 31 * 24 * 60 * 60 * 1_000

  /// The most parked ops one actor holds in one conversation; the oldest are dropped first.
  static let parkedPerActor = 200

  /// The largest frame body a parked op keeps; a bigger frame is dropped instead of parked.
  static let parkedMaxPayloadBytes = 65_536

  /// How long a received message's tombstone gates a resend: 35 days, past the resend window.
  static let tombstoneRetentionMs = MessageRetention.tombstoneMs

  /// The target an op may touch: a stored row that is not a system line and was not deleted. A
  /// tombstone is not needed here, since a tombstoned message has no row.
  static func isTargetable(_ target: MessageRecord) -> Bool {
    target.deletedAt == nil && !KotlinText.equals(target.type, MessageType.system.rawValue)
  }

  /// Sets `reactorDid`'s reaction to `target` (`emoji` nil removes it) when `at` is newer than the
  /// row it has; a removal keeps the row with a null emoji so an older add cannot return.
  ///
  /// - Returns: whether the reaction row changed.
  static func applyReaction(
    messageStore: MessageStore, target: MessageRecord, reactorDid: String, emoji: String?,
    at: Int64
  ) async throws -> Bool {
    if !isTargetable(target) { return false }
    if let current = try await messageStore.reactionAt(
      messageId: target.id, reactorDid: reactorDid),
      current >= at
    {
      return false
    }
    try await messageStore.upsertReaction(
      MessageReactionRecord(messageId: target.id, reactorDid: reactorDid, emoji: emoji, at: at))
    return true
  }

  /// Pins `target` for `actorDid` until `until` (0 for never), or takes its pin off when `until` is
  /// nil, when `at` is newer than the pin row it has; an unpin keeps the row with a null `until` so
  /// an older pin cannot return. A pin that has already run out is an unpin. The chat holds at most
  /// `PinRules.maxPins` pins: the one with the smallest `at` goes, here as on every device. A pin
  /// that holds writes the system line, unless it is the one that went. An explicit unpin of a pin
  /// that held writes one too; an unpin of a pin that had run out or been dropped, or a pin that
  /// has already run out when it arrives, writes none.
  ///
  /// A pin whose `at` is more than `PinRules.maxFutureMs` ahead of `now` is dropped.
  ///
  /// - Returns: whether the pin row changed.
  static func applyPin(
    messageStore: MessageStore, target: MessageRecord, actorDid: String, until: Int64?, at: Int64,
    now: Int64
  ) async throws -> Bool {
    if !isTargetable(target) || target.viewOnce || at > now + PinRules.maxFutureMs {
      return false
    }
    let current = try await messageStore.getPin(messageId: target.id)
    if let current, current.at > at || (current.at == at && actorDid <= (current.by ?? "")) {
      return false
    }
    let wasPinned = current?.until.map { PinRules.isActive(until: $0, now: now) } ?? false
    let holds = until.map { PinRules.isActive(until: $0, now: now) } ?? false
    try await messageStore.upsertPin(
      MessagePinRecord(
        messageId: target.id, at: at, until: holds ? until : nil, by: actorDid))
    if !holds {
      if until == nil && wasPinned {
        try await messageStore.insertNewMessage(
          systemLine(
            conversationId: target.conversationId,
            content: SystemLineCodec.unpinContent(messageId: target.id, byDid: actorDid), at: now))
      }
      return true
    }
    let pinned = try await messageStore.activePins(conversationId: target.conversationId, now: now)
    let dropped = pinned.prefix(max(0, pinned.count - PinRules.maxPins))
    for pin in dropped { try await messageStore.clearPin(messageId: pin.messageId) }
    if !dropped.contains(where: { KotlinText.equals($0.messageId, target.id) }) {
      try await messageStore.insertNewMessage(
        systemLine(
          conversationId: target.conversationId,
          content: SystemLineCodec.pinContent(messageId: target.id, byDid: actorDid), at: now))
    }
    return true
  }

  /// Replaces the text and the link preview of `target` with the edit's, when `target` is a
  /// message `authorDid` sent that is not deleted, not view-once and within the limit of its type,
  /// and the edit's counter is newer than the row's last. The status, the time, the unread state
  /// and the lifetime stay as they are. The thumbnail of the old preview goes, a new one is
  /// stored, and the quote of every row that quotes `target` is rewritten, all in the caller's
  /// transaction.
  ///
  /// - Returns: whether the row was edited.
  static func applyEdit(
    messageStore: MessageStore, target: MessageRecord, authorDid: String, edit: MessageEditBody
  ) async throws -> Bool {
    if !isTargetable(target) || target.viewOnce
      || !KotlinText.equals(target.wireSenderId, authorDid)
    {
      return false
    }
    let isCaption = !KotlinText.equals(target.type, MessageType.text.rawValue)
    if isCaption {
      if edit.text.unicodeScalars.count > CaptionLimit.chat.maxLength { return false }
    } else if MessageText.isOverChatBudget(edit.text) {
      return false
    }

    // A caption has no link preview and no mentions: only a text row of a group keeps them
    let preview = isCaption ? nil : edit.linkPreview
    let stored = preview.flatMap(LinkPreviewCodec.encodeStored)
    let isGroup = try await messageStore.isGroup(conversationId: target.conversationId)
    let mentions = isCaption || !isGroup ? [] : edit.mentions
    if try await messageStore.applyEdit(
      messageId: target.id, text: edit.text, linkPreview: stored,
      mentions: MentionsCodec.encode(mentions), at: edit.at) == 0
    {
      return false
    }
    // An edit that adds a mention of us marks the chat only while the row is still unread, and
    // never notifies; one that takes it away leaves the mark until the chat is read
    if isUnreadIncoming(target), !mentions.isEmpty,
      let ours = try await messageStore.ourGroupDid(conversationId: target.conversationId),
      mentions.contains(where: { KotlinText.equals($0.did, ours) })
    {
      try await messageStore.markUnreadMention(conversationId: target.conversationId)
    }

    try await messageStore.deleteThumb(messageId: target.id)
    if let thumb = preview?.thumb {
      try await messageStore.insertThumb(
        LinkPreviewThumbRecord(messageId: target.id, thumb: Data(thumb)))
    }
    try await rewriteQuotes(
      messageStore: messageStore, target: target, snippet: ReplyToCodec.snippetOf(edit.text))
    return true
  }

  /// Parks the frame of `kind` from `actorDid` for the message `targetSenderDid` sent as
  /// `targetWireId`, to be applied when it arrives. One row per (target, kind, actor), kept at its
  /// newest `at`; rows older than `parkedRetentionMs` go, and an actor holds at most
  /// `parkedPerActor` per conversation, the oldest arrival dropped first.
  ///
  /// - Returns: whether the op is parked now.
  static func park(
    messageStore: MessageStore, conversationId: String, targetSenderDid: String,
    targetWireId: String, kind: PendingOpKind, actorDid: String, payload: String, at: Int64,
    now: Int64
  ) async throws -> Bool {
    if payload.utf8.count > parkedMaxPayloadBytes { return false }
    if kind == .pin && at > now + PinRules.maxFutureMs { return false }
    if let existing = try await messageStore.pendingOpAt(
      targetSenderDid: targetSenderDid, targetWireId: targetWireId, kind: kind.rawValue,
      actorDid: actorDid), existing >= at
    {
      return true
    }
    try await messageStore.upsertPendingOp(
      MessagePendingOpRecord(
        targetSenderDid: targetSenderDid, targetWireId: targetWireId, kind: kind.rawValue,
        actorDid: actorDid, conversationId: conversationId, payload: payload, at: at,
        receivedAt: now))
    try await messageStore.prunePendingOps(before: now - parkedRetentionMs)
    let over =
      try await messageStore.countPendingOps(conversationId: conversationId, actorDid: actorDid)
      - parkedPerActor
    if over > 0 {
      try await messageStore.dropOldestPendingOps(
        conversationId: conversationId, actorDid: actorDid, count: over)
    }
    return true
  }

  /// Applies and removes what is parked for `stored`, the message just inserted, in the
  /// transaction that inserted it. An op filed under another conversation than the row's, one past
  /// its retention and one that no longer reads is removed without applying.
  static func applyParked(messageStore: MessageStore, stored: MessageRecord, now: Int64)
    async throws
  {
    let ops = try await messageStore.getPendingOpsFor(
      targetSenderDid: stored.wireSenderId, targetWireId: stored.wireId)
    if ops.isEmpty { return }
    var newestPin: (actorDid: String, body: PinBody)?
    for op in ops {
      if !KotlinText.equals(op.conversationId, stored.conversationId)
        || op.receivedAt < now - parkedRetentionMs
      {
        continue
      }
      guard let parsed = try? JSONObject(parsing: op.payload) else { continue }
      let body = JSONValue.object(parsed)
      if KotlinText.equals(op.kind, PendingOpKind.reaction.rawValue) {
        if let reaction = ReactionBody.decode(body) {
          _ = try await applyReaction(
            messageStore: messageStore, target: stored, reactorDid: op.actorDid,
            emoji: reaction.emoji, at: reaction.at)
        }
      } else if KotlinText.equals(op.kind, PendingOpKind.pin.rawValue) {
        if let pin = PinBody.decode(body), pin.at <= now + PinRules.maxFutureMs,
          newestPin.map({ (pin.at, op.actorDid) > ($0.body.at, $0.actorDid) }) ?? true
        {
          newestPin = (op.actorDid, pin)
        }
      } else if KotlinText.equals(op.kind, PendingOpKind.edit.rawValue) {
        if let edit = MessageEditBody.decode(body) {
          _ = try await applyEdit(
            messageStore: messageStore, target: stored, authorDid: op.actorDid, edit: edit)
        }
      }
    }
    if let newestPin {
      _ = try await applyPin(
        messageStore: messageStore, target: stored, actorDid: newestPin.actorDid,
        until: newestPin.body.until, at: newestPin.body.at, now: now)
    }
    try await messageStore.deletePendingOpsFor(
      targetSenderDid: stored.wireSenderId, targetWireId: stored.wireId)
  }

  /// Whether `row` is a received message that is not read yet, so it is part of its
  /// conversation's unread count. A received row has a local id of its own.
  static func isUnreadIncoming(_ row: MessageRecord) -> Bool {
    !KotlinText.equals(row.wireId, row.id)
      && !KotlinText.equals(row.status, MessageStatus.read.rawValue)
  }

  /// Turns `row` into the placeholder of a deleted message, in the caller's transaction: the text,
  /// preview, quote and references are cleared and `deleted_at` is stamped; the thumbnail, the
  /// reactions, the pin, the parked ops and the control-outbox rows that name it go, except the `DELETE`
  /// rows that still ask the peers to remove a message of ours; and the quotes of it lose their
  /// snippet. The items, their files and the packed copy are the caller's.
  ///
  /// The conversation row is written too, with one off its unread count for an unread received
  /// message, so the chat list shows the newest remaining message and the new count at once.
  ///
  /// - Returns: false when the row was erased before, which changes nothing.
  static func eraseInPlace(
    messageStore: MessageStore, row: MessageRecord, now: Int64, purgingCopies: Bool = true
  ) async throws -> Bool {
    if try await messageStore.markErased(
      messageId: row.id, deletedAt: now, purgingCopies: purgingCopies) == 0
    {
      return false
    }
    try await messageStore.noteErased(
      conversationId: row.conversationId, wasUnread: isUnreadIncoming(row))
    try await messageStore.deleteThumb(messageId: row.id)
    try await messageStore.deleteReactionsFor(messageId: row.id)
    try await messageStore.clearPin(messageId: row.id)
    try await messageStore.deletePendingOpsFor(
      targetSenderDid: row.wireSenderId, targetWireId: row.wireId)
    try await messageStore.deleteControlOutboxExceptDeletesFor(
      senderDid: row.wireSenderId, wireId: row.wireId)
    try await rewriteQuotes(messageStore: messageStore, target: row, snippet: nil)
    return true
  }

  /// Removes the message `row` and what points at it, for a message that goes from this device
  /// (expiry, delete for me), in the caller's transaction: a received message leaves a tombstone,
  /// kept `tombstoneRetentionMs`, so a resend after a ratchet reset cannot bring it back; the
  /// quotes of it lose their snippet; the control-outbox rows that name it go, except the `DELETE`
  /// rows that still ask the peers to remove a message of ours; and the row goes, with its items,
  /// previews, recipients, thumbnail and reactions by foreign key. The files of the items and the
  /// unread count are the caller's.
  static func removeRow(
    messageStore: MessageStore, row: MessageRecord, now: Int64, purgingCopies: Bool = true
  ) async throws {
    // A received message has a local id of its own, apart from the id it travelled under
    if !KotlinText.equals(row.wireId, row.id) {
      try await writeTombstone(
        messageStore: messageStore, conversationId: row.conversationId,
        senderDid: row.wireSenderId, wireId: row.wireId, now: now)
    }
    try await rewriteQuotes(messageStore: messageStore, target: row, snippet: nil)
    try await messageStore.deleteControlOutboxExceptDeletesFor(
      senderDid: row.wireSenderId, wireId: row.wireId)
    try await messageStore.deleteMessageById(row.id, purgingCopies: purgingCopies)
  }

  /// Writes the tombstone of (message `senderDid`, `wireId`) in `conversationId`, gating until
  /// `tombstoneRetentionMs` after `now`.
  static func writeTombstone(
    messageStore: MessageStore, conversationId: String, senderDid: String, wireId: String,
    now: Int64
  ) async throws {
    // Nothing parked for it can apply now: the message never gets a row
    try await messageStore.deletePendingOpsFor(targetSenderDid: senderDid, targetWireId: wireId)
    try await messageStore.insertTombstone(
      MessageTombstoneRecord(
        senderDid: senderDid, messageId: wireId, conversationId: conversationId, createdAt: now,
        purgeAt: now + tombstoneRetentionMs))
  }

  /// `reply` as a received message stores it: without its snippet when the original it quotes is
  /// deleted here, or has a tombstone and no row (a delete that arrived before it), so a reply
  /// that comes late quotes nothing a delete took away. A reply that names no sender names nothing
  /// and is left as it is.
  static func quoteAsStored(messageStore: MessageStore, reply: ReplyTo?, now: Int64) async throws
    -> ReplyTo?
  {
    guard var reply, !KotlinText.isBlank(reply.senderId), reply.text != nil else { return reply }
    let original = try await messageStore.findBySenderAndWireId(
      senderDid: reply.senderId, wireId: reply.id)
    let gone =
      if let original {
        original.deletedAt != nil
      } else {
        try await messageStore.isTombstoned(senderDid: reply.senderId, wireId: reply.id, now: now)
      }
    if gone { reply.text = nil }
    return reply
  }

  /// The lifetime a message sent into `conversation` carries, in seconds: the chat's setting for a
  /// direct or group chat, nil for off and for a whistle or a note, whose messages never carry one.
  static func lifetimeOf(_ conversation: ConversationRecord?) -> Int? {
    guard let conversation, carriesTimer(conversation) else { return nil }
    return conversation.disappearSecs > 0 ? conversation.disappearSecs : nil
  }

  /// When a message another device of ours sent disappears here: its lifetime after `sentAt`, when
  /// it left that device, which is never counted from later than `now`. A device that does not say
  /// when has it counted from `now`: the message may stay a little longer, and is not lost. Nil for
  /// one with no lifetime, and in a chat without timers.
  static func expiryOfSent(
    in type: ConversationType?, ttlSecs: Int?, sentAt: Int64?, now: Int64
  ) -> Int64? {
    guard type == .direct || type == .group, let ttlSecs else { return nil }
    return min(sentAt ?? now, now) + Int64(ttlSecs) * 1_000
  }

  /// The timer a message sent into `conversation` carries on the wire: the setting and its
  /// revision once the chat has had one (`docs/protocols/whistles.md`, "Messages, receipts and the
  /// ratchet"), so a peer that missed the `chat-timer` frame learns it from the next message. Nil
  /// before the first change, and for a whistle or a note.
  static func timerOf(_ conversation: ConversationRecord?) -> ChatTimer? {
    guard let conversation, carriesTimer(conversation), conversation.disappearRev > 0 else {
      return nil
    }
    return ChatTimer(secs: conversation.disappearSecs, rev: conversation.disappearRev)
  }

  private static func carriesTimer(_ conversation: ConversationRecord) -> Bool {
    KotlinText.equals(conversation.type, ConversationType.direct.rawValue)
      || KotlinText.equals(conversation.type, ConversationType.group.rawValue)
  }

  /// Adopts `timer` as the disappearing-messages setting of `conversationId` when it supersedes the
  /// stored one (`ChatTimerCodec.supersedes`) and is within `ChatTimerCodec.maxRevJump` of its
  /// revision, and writes the system line when the lifetime changed. A whistle keeps a
  /// device-local setting that nothing on the wire changes, and a conversation with neither a
  /// direct nor a group type has none.
  ///
  /// - Parameters:
  ///   - byDid: the DID the change came from in the chat, nil when it was learned from a message.
  ///   - lineAt: the time the system line is drawn at.
  /// - Returns: whether the setting changed.
  static func adoptTimer(
    messageStore: MessageStore, conversationStore: ConversationStore, conversationId: String,
    timer: ChatTimer, byDid: String?, lineAt: Int64
  ) async throws -> Bool {
    guard let conversation = try await conversationStore.getConversationById(conversationId),
      carriesTimer(conversation)
    else { return false }
    let current = ChatTimer(secs: conversation.disappearSecs, rev: conversation.disappearRev)
    guard ChatTimerCodec.isWithinJump(timer, current), ChatTimerCodec.supersedes(timer, current)
    else { return false }
    let moved = try await conversationStore.updateDisappear(
      conversationId: conversationId, secs: timer.secs, rev: timer.rev,
      expectedSecs: current.secs, expectedRev: current.rev)
    if moved == 0 { return false }
    if timer.secs != current.secs {
      try await messageStore.insertNewMessage(
        systemLine(
          conversationId: conversationId,
          content: SystemLineCodec.timerContent(secs: timer.secs, byDid: byDid), at: lineAt))
    }
    return true
  }

  /// Rewrites the snippet of every quote of `target` in its conversation to `snippet`, or removes
  /// it when `snippet` is nil. A quote names its original by sender and id, so only a row whose
  /// quote names `target`'s own sender is touched.
  static func rewriteQuotes(
    messageStore: MessageStore, target: MessageRecord, snippet: String?
  ) async throws {
    for row in try await messageStore.getQuotingRows(
      conversationId: target.conversationId, wireId: target.wireId)
    {
      try await rewriteQuote(messageStore: messageStore, row: row, snippet: snippet) {
        KotlinText.equals($0.senderId, target.wireSenderId)
      }
    }
  }

  /// A tombstone for each received message in `gone`, as `removeRow` leaves one, so a resend after
  /// a ratchet reset does not bring a cleared or expired message back.
  static func tombstoneReceived(messageStore: MessageStore, gone: [DeletedMessageRow], now: Int64)
    async throws
  {
    try await tombstoneAll(
      messageStore: messageStore,
      gone: gone.filter { !KotlinText.equals($0.wireId, $0.id) }, now: now)
  }

  /// A tombstone for each message in `gone`, ours included: the history of the main device could
  /// still bring them back.
  static func tombstoneAll(messageStore: MessageStore, gone: [DeletedMessageRow], now: Int64)
    async throws
  {
    for row in gone
    where row.type.map({ !KotlinText.equals($0, MessageType.system.rawValue) }) ?? true {
      try await writeTombstone(
        messageStore: messageStore, conversationId: row.conversationId,
        senderDid: row.wireSenderId, wireId: row.wireId, now: now)
    }
  }

  /// The quote of every row that is not in `gone` and names one of the `gone` messages loses its
  /// snippet, as `rewriteQuotes` does for one of them: a single pass over the rows that carry a
  /// quote in the conversations concerned.
  static func removeQuotesOf(messageStore: MessageStore, gone: [DeletedMessageRow]) async throws {
    let named = Set(gone.map { QuotedKey(senderId: $0.wireSenderId, wireId: $0.wireId) })
    let goneIds = Set(gone.map { CodeUnitKey($0.id) })
    var conversations: [String] = []
    var seen = Set<CodeUnitKey>()
    for row in gone where seen.insert(CodeUnitKey(row.conversationId)).inserted {
      conversations.append(row.conversationId)
    }
    for conversationId in conversations {
      for row in try await messageStore.getQuotingRowsOf(conversationId: conversationId)
      where !goneIds.contains(CodeUnitKey(row.id)) {
        try await rewriteQuote(messageStore: messageStore, row: row, snippet: nil) {
          named.contains(QuotedKey(senderId: $0.senderId, wireId: $0.id))
        }
      }
    }
  }

  /// What a quote names its original by.
  private struct QuotedKey: Hashable {
    let senderId: CodeUnitKey
    let wireId: CodeUnitKey

    init(senderId: String, wireId: String) {
      self.senderId = CodeUnitKey(senderId)
      self.wireId = CodeUnitKey(wireId)
    }
  }

  /// Rewrites the quote of `row` to `snippet` when `names` says it is of the message in question.
  /// Without a snippet the quote reads as "original not found": no text, and no media kind left
  /// to describe what is not there.
  private static func rewriteQuote(
    messageStore: MessageStore, row: MessageRecord, snippet: String?,
    where names: (ReplyTo) -> Bool
  ) async throws {
    guard var quote = ReplyToCodec.decode(row.replyQuote), names(quote) else { return }
    quote.text = snippet
    if snippet == nil { quote.kind = .text }
    try await messageStore.updateReplyQuote(messageId: row.id, quote: ReplyToCodec.encode(quote))
  }

  /// Writes `name` as the name of `did` in the participant list of `conversation`, which the chat
  /// screen names senders from.
  static func renameParticipant(
    conversationStore: ConversationStore, conversation: ConversationRecord, did: String,
    name: String
  ) async throws {
    let renamed = ConversationMapper.toDomainModel(conversation).participants.map { participant in
      var participant = participant
      if KotlinText.equals(participant.userId, did) { participant.displayName = name }
      return participant
    }
    try await conversationStore.updateParticipants(
      conversationId: conversation.id,
      participants: ConversationMapper.serializeParticipants(renamed))
  }

  /// A `SYSTEM` message that says `content` in `conversationId` at `at`. Read, never unread: a
  /// system line must not count towards the unread badge. Not attributed to anyone.
  static func systemLine(conversationId: String, content: String, at: Int64) -> MessageRecord {
    let id = WireLimits.newID()
    return MessageRecord(
      id: id, wireId: id, conversationId: conversationId, senderId: "", content: content,
      timestamp: at, status: MessageStatus.read.rawValue, type: MessageType.system.rawValue)
  }
}
