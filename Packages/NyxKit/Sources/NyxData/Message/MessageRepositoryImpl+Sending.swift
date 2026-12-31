import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// Storing a message, sending it to its conversation and storing what arrives.
extension MessageRepositoryImpl {
  public func sendMessage(_ message: Message) async throws -> Message {
    if try await isNoteToSelf(message.conversationId) { return try await keepNote(message) }
    return try await sendToConversation(message)
  }

  /// Stores `message` of the note to self as `sent` and moves the conversation to its time, in one
  /// transaction. It never enters `dispatch`: there is no recipient, so nothing is packed, no
  /// outbox row is written and no socket is used. The other devices of the account are told through
  /// the sync outbox, which writes nothing for an account of one device.
  private func keepNote(_ message: Message) async throws -> Message {
    let note = message.with(status: .sent)
    try await transaction {
      try await storeMessage(note)
      try await conversationStore.updateTimestamp(
        conversationId: note.conversationId, timestamp: note.timestamp,
        now: clock.currentTimeMillis)
    }
    await recordSent(note)
    return note
  }

  public func storeForSending(_ messages: [Message]) async throws -> [Message] {
    var rows: [(row: Message, isNote: Bool)] = []
    for message in messages {
      if try await isNoteToSelf(message.conversationId) {
        rows.append((message.with(status: .sent), true))
      } else {
        rows.append((try await asSending(message), false))
      }
    }
    let chosen = rows
    let stored = try await transaction {
      var stored: [(row: Message, isNote: Bool)] = []
      for (row, isNote) in chosen {
        stored.append((try await storeMessage(row), isNote))
        try await conversationStore.updateTimestamp(
          conversationId: row.conversationId, timestamp: row.timestamp,
          now: clock.currentTimeMillis)
      }
      return stored
    }
    for (note, isNote) in stored where isNote { await recordSent(note) }
    return stored.map(\.row)
  }

  @discardableResult
  public func sendStored(messageId: String) async throws -> Message? {
    try await tracked(messageId) { holders in
      // Another holder is sending it already: a resend the user tapped, or the sweep's
      guard holders == 1, let row = try await getMessage(messageId: messageId),
        row.status == .sending
      else { return nil }
      return try await sendRow(row, movingConversation: false)
    }
  }

  private func isNoteToSelf(_ conversationId: String) async throws -> Bool {
    let entity = try await conversationStore.getConversationById(conversationId)
    return entity.map { KotlinText.equals($0.type, ConversationType.noteToSelf.rawValue) } ?? false
  }

  /// `message` as a send stores it: `sending`, under the lifetime the chat has now, whose clock
  /// starts when the mediator takes it.
  private func asSending(_ message: Message) async throws -> Message {
    var sending = message.with(status: .sending)
    if sending.ttlSecs == nil {
      sending.ttlSecs = MessageControlOps.lifetimeOf(
        try await conversationStore.getConversationById(message.conversationId))
    }
    return sending
  }

  private func sendToConversation(_ message: Message) async throws -> Message {
    try await tracked(message.id) { _ in
      // What is stored is what is sent: a whistle's message has no preview in either
      let stored = try await storeMessage(try await asSending(message))
      return try await sendRow(stored, movingConversation: true)
    }
  }

  /// Sends a message whose `sending` row exists, so a failure settles it instead of reaching the
  /// caller, who would take the message for one that was never stored and send it again.
  private func sendRow(_ message: Message, movingConversation: Bool) async throws -> Message {
    do {
      if movingConversation {
        try await conversationStore.updateTimestamp(
          conversationId: message.conversationId, timestamp: message.timestamp,
          now: clock.currentTimeMillis)
      }

      // A whistle that is still PENDING has the opener DID as its only recipient, and nothing
      // but the open is ever packed to it. The row stays queued as it is and goes out after the
      // accept (`flushWhistleQueue(conversationId:)`).
      if try await isPendingWhistle(message.conversationId) {
        log.info("Message queued: the whistle is still pending")
        return message
      }

      let key = CodeUnitKey(message.id)
      firstSends.withLock { _ = $0.insert(key) }
      defer { firstSends.withLock { _ = $0.remove(key) } }
      return try await dispatch(message)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.error("Message stored but its send failed: \(errorTypeName(error))")
      // A row that cannot be settled stays as it is, and the caller still gets the message back
      return (try? await markFailed(message)) ?? message.with(status: .failed)
    }
  }

  /// Writes `message` and the thumbnail of its link preview, if it has one, in one transaction.
  /// The preview is not stored for a whistle conversation, whatever the message carries.
  ///
  /// - Returns: The message as stored: `message`, without its preview where none is kept.
  @discardableResult
  func storeMessage(_ message: Message) async throws -> Message {
    guard message.linkPreview != nil else {
      try await messageStore.insertMessage(MessageMapper.toEntity(message))
      return message
    }
    var kept = message
    if try await isWhistle(message.conversationId) { kept.linkPreview = nil }
    let row = kept.linkPreview?.thumb.map {
      LinkPreviewThumbRecord(messageId: kept.id, thumb: Data($0))
    }
    let stored = kept
    let messageStore = messageStore
    try await transaction {
      try await messageStore.insertMessage(MessageMapper.toEntity(stored))
      if let row { try await messageStore.insertThumb(row) }
    }
    return stored
  }

  @discardableResult
  public func saveIncomingMessage(_ message: Message) async throws -> IncomingSave {
    try await storeIncoming(message, timer: nil)
  }

  @discardableResult
  public func saveIncomingMessage(_ message: Message, timer: ChatTimer) async throws
    -> IncomingSave
  {
    try await storeIncoming(message, timer: timer)
  }

  public func isTombstoned(senderDid: String, wireId: String) async throws -> Bool {
    try await messageStore.isTombstoned(
      senderDid: senderDid, wireId: wireId, now: clock.currentTimeMillis)
  }

  /// What waited for the message is applied in the same transaction: the reactions and edits that
  /// arrived before it (`MessageControlOps.applyParked`), and the `timer` it carries as the chat's
  /// setting, whose system line is drawn just before it. A message with a tombstone is not
  /// stored.
  private func storeIncoming(_ message: Message, timer: ChatTimer?) async throws -> IncomingSave {
    var kept = message
    if kept.linkPreview != nil, try await isWhistle(kept.conversationId) { kept.linkPreview = nil }
    let stored = kept
    let thumb = stored.linkPreview?.thumb.map {
      LinkPreviewThumbRecord(messageId: stored.id, thumb: Data($0))
    }
    let messageStore = messageStore
    let conversationStore = conversationStore
    let now = clock.currentTimeMillis
    // One transaction: the pair is looked up inside the one that inserts, so a replay of the frame
    // finds the row and bumps nothing, and a row is never there without its bump.
    return try await transaction {
      if try await messageStore.findBySenderAndWireId(
        senderDid: stored.wireSenderId, wireId: stored.wireId) != nil
      {
        return .replayed
      }
      if try await messageStore.isTombstoned(
        senderDid: stored.wireSenderId, wireId: stored.wireId, now: now)
      {
        _ = try await messageStore.clampUnreadCount(stored.conversationId)
        return .replayed
      }
      // A reply to a message that is deleted here is stored without what it quoted
      var withQuote = stored
      withQuote.replyTo = try await MessageControlOps.quoteAsStored(
        messageStore: messageStore, reply: stored.replyTo, now: now)
      let row = MessageMapper.toEntity(withQuote)
      try await messageStore.insertNewMessage(row)
      if let thumb { try await messageStore.insertThumb(thumb) }
      try await MessageControlOps.applyParked(messageStore: messageStore, stored: row, now: now)
      if let timer {
        _ = try await MessageControlOps.adoptTimer(
          messageStore: messageStore, conversationStore: conversationStore,
          conversationId: stored.conversationId, timer: timer, byDid: nil,
          lineAt: stored.timestamp - 1)
      }
      try await conversationStore.updateTimestamp(
        conversationId: stored.conversationId, timestamp: stored.timestamp, now: now)
      let mentioned = try await mentionsUs(stored)
      try await conversationStore.incrementUnreadCount(stored.conversationId, mentionsUs: mentioned)
      return IncomingSave(stored: true)
    }
  }

  /// Whether `message` names our group DID in its group.
  private func mentionsUs(_ message: Message) async throws -> Bool {
    if message.mentions.isEmpty { return false }
    guard let ours = try await groupMemberStore.getOurGroupDid(groupId: message.conversationId)
    else { return false }
    return message.mentions.contains { KotlinText.equals($0.did, ours) }
  }

  private func isWhistle(_ conversationId: String) async throws -> Bool {
    try await conversationStore.getConversationById(conversationId).map {
      KotlinText.equals($0.type, ConversationType.whistle.rawValue)
    } ?? false
  }
}
