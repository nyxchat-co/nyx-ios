import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// The DIDComm bodies of a chat message and of an attachment message.
extension MessageRepositoryImpl {
  /// The DIDComm envelope for an outgoing chat message.
  ///
  /// Built by hand for both the 1:1 and the group path so the message body is always carried as
  /// an opaque string and the message id is always ours. Handing `NaviaManager.packRouted` raw
  /// text lets it reinterpret user content as an envelope.
  ///
  /// The body leaves without U+0000 (`docs/protocols/whistles.md`, "Messages, receipts and the
  /// ratchet"): the organisation gateway drops a basic message whose text carries one. Applied here
  /// rather than when the row is written, so a resend of a row stored before this rule existed goes
  /// out clean as well.
  ///
  /// A reply carries its quote in the body, as an object (`docs/protocols/whistles.md`, "Messages,
  /// receipts and the ratchet"); the resend paths come through here too, so a retried reply keeps
  /// it. A plain message's body stays the string it always was.
  ///
  /// A link preview travels in the same object (`link_preview`). The body is measured whole, once
  /// serialised, and the preview is dropped when it takes the body over
  /// `MessageText.maxChatTextBytes`: the text and the `mentions` of a group message still go.
  func chatEnvelope(_ message: Message) async throws -> String {
    let content = WireLimits.withoutNul(message.content)
    // A message read back from the database has its preview without the picture, which is in its
    // own table
    var stored = message.linkPreview
    if let preview = stored, preview.thumb == nil, preview.hasThumb {
      stored = preview.withThumb(
        try await messageStore.thumbOf(messageId: message.id).map { [UInt8]($0) })
    }
    let timer = try await timerFor(message)
    // Counted on the text that leaves, which has no U+0000
    let mentions = MentionsCodec.validated(message.mentions, text: content)
    let preview = stored.flatMap {
      ReplyToCodec.isOverBudget(
        content, replyTo: message.replyTo, linkPreview: $0, timer: timer,
        mentions: mentions) ? nil : $0
    }
    var envelope = JSONObject()
    envelope.put(Self.fieldID, message.wireId)
    envelope.put(Self.fieldType, DIDCommType.basicMessage.rawValue)
    envelope[Self.fieldBody] = ReplyToCodec.bodyOf(
      content, replyTo: message.replyTo, linkPreview: preview, timer: timer,
      mentions: mentions)
    try await putSentAt(message, in: &envelope)
    return try Self.text(of: envelope)
  }

  /// Adds the message's own time to an envelope of a message written before its send
  /// (`writtenEarlier`): a resend of history, or a replay of the outbox. The receiver stores it
  /// where it was written, so messages written offline sit in the order they were written even when
  /// their replays reach the mediator in another order. A first send leaves it out: the receiver
  /// stamps it with the mediator's time, which does not depend on this device's clock. So does
  /// every send of a whistle's: the organisation files by its own clock, and the source's clock is
  /// no business of it.
  private func putSentAt(_ message: Message, in envelope: inout JSONObject) async throws {
    guard Self.writtenEarlier else { return }
    let conversation = try await conversationStore.getConversationById(message.conversationId)
    if KotlinText.equals(conversation?.type ?? "", ConversationType.whistle.rawValue) { return }
    envelope.put(RatchetWire.fieldSentAt, message.timestamp)
  }

  /// The `timer` a send of `message` carries, and the lifetime its row holds is set to the same
  /// `ChatTimer.secs` while its clock has not started: the row was stored with the setting of its
  /// composing, and a retry, a replay or an upload that ended later goes out with the setting of
  /// now, so the receiver's copy and ours would run different clocks.
  ///
  /// A row whose clock runs already keeps its lifetime, and so does its wire form: a resend of it
  /// after a ratchet reset carries that lifetime, not the setting of now, so the receiver's copy
  /// runs the clock ours does. Such a lifetime that is not the chat's setting travels one revision
  /// below the chat's, which neither supersedes nor ties the setting a peer already has (the
  /// receiver adopts a timer that wins and keeps its own otherwise), and as no timer at all when
  /// the chat has had one change only.
  private func timerFor(_ message: Message) async throws -> ChatTimer? {
    let timer = MessageControlOps.timerOf(
      try await conversationStore.getConversationById(message.conversationId))
    let setting = timer.flatMap { $0.secs > 0 ? $0.secs : nil }
    if try await messageStore.stampLifetime(messageId: message.id, ttlSecs: setting) > 0 {
      return timer
    }
    guard let timer else { return nil }
    let own = try await messageStore.getMessageById(message.id)?.ttlSecs
    if own == setting { return timer }
    guard timer.rev > 1 else { return nil }
    return ChatTimer(secs: own ?? 0, rev: timer.rev - 1)
  }

  /// The DIDComm envelope of an attachment message: its descriptor
  /// (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`") as the body, a
  /// JSON object, under the message's wire id. Built by hand for the reason `chatEnvelope` is.
  func attachmentEnvelope(_ message: Message, _ payload: AttachmentPayload) async throws -> String {
    var envelope = JSONObject()
    envelope.put(Self.fieldID, message.wireId)
    envelope.put(Self.fieldType, DIDCommType.attachment.rawValue)
    envelope[Self.fieldBody] = .object(payload.descriptor)
    try await putSentAt(message, in: &envelope)
    return try Self.text(of: envelope)
  }

  /// The JSON text of `envelope`, as org.json's `toString()` writes it.
  ///
  /// - Throws: `UnwritableEnvelopeError` where `toString()` returns null, for an object holding a
  ///   NaN or an infinity, which the pack on Android then refuses.
  static func text(of envelope: JSONObject) throws -> String {
    guard let text = envelope.serialized() else { throw UnwritableEnvelopeError() }
    return text
  }

  /// The payload of `message` for `recipientDids`, or nil, logged, when its items cannot make one.
  func attachmentPayloadOf(
    _ message: Message, recipientDids: [String], conversationType: ConversationType
  ) async throws -> AttachmentPayload? {
    let payload = try await outgoingAttachments.payloadOf(
      message.id, caption: message.content, recipientDids: recipientDids,
      conversationType: conversationType, timer: try await timerFor(message),
      viewOnce: message.viewOnce)
    if payload == nil { log.error("Attachment message has no descriptor to send") }
    return payload
  }
}
