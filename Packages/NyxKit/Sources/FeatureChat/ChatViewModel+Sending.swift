import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// Sending the draft and its attachments, and the whistle warning that can hold it.
extension ChatViewModel {
  /// Sends a new message.
  ///
  /// With a voice note or attachments pending the draft is their caption and the message is theirs
  /// (`sendVoiceNote()`, `sendAttachments()`); otherwise it is a text.
  ///
  /// The row is stored as typed, only trimmed; the repository removes U+0000 when it packs the
  /// body (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). A draft of nothing
  /// but U+0000 and whitespace would leave as an empty or blank body, so it is ignored like an
  /// empty one.
  public func sendMessage() {
    if let editing = state.editing {
      sendEdit(editing)
      return
    }
    if state.pendingVoiceNote != nil {
      sendVoiceNote()
      return
    }
    if state.hasPendingAttachments {
      sendAttachments()
      return
    }

    let messageText = KotlinText.trim(state.messageInput)
    guard MessageText.hasText(messageText) else { return }

    // A whistle that is still PENDING has no thread DID to address, and a CLOSED one has been torn
    // down on both sides. The composer is disabled while PENDING, and absent once CLOSED or while
    // the conversation has not loaded (`ChatUiState.showsComposer`); this is the guard for anything
    // that reaches the method anyway (a hardware keyboard's return key, a stale evaluation).
    guard state.canSendMessage else { return }

    // the protocol: the organisation gateway ACKs and drops a whistle message over the limit with
    // no receipt, so it would sit at SENT and never arrive. The composer hides Send past the limit;
    // this is the guard behind it. The draft stays so nothing typed is lost.
    if state.isMessageOverLimit {
      state.messageTooLong = true
      return
    }

    // Every chat text is held to the byte budget that keeps its frames under the app's frame
    // budget (docs/protocols/attachments.md, "Limits"); the use case would refuse it after the
    // draft is cleared, where nothing shows it. Direct and group chats show no counter, so Send
    // stays and this says why nothing left. A whistle draft never gets here over the budget: its 16
    // 000 characters take at most 96 000 bytes, and the limit above refuses it first.
    if MessageText.isOverChatBudget(messageText) {
      messageSource.send(.errorMessageTooLong)
      return
    }

    // The sender DID is the conversation's current user participant (pairwise DID)
    guard let conversation = state.conversation else {
      handleError(ChatStateError("Cannot send message: conversation not loaded"))
      return
    }
    guard let senderDid = conversation.participants.first(where: \.isCurrentUser)?.userId else {
      handleError(ChatStateError("Cannot send message: sender DID not found in conversation"))
      return
    }

    // Clear input immediately for better UX, and the reply with it: it belongs to this text. The
    // link preview goes along when its link is still in the text, and then clears.
    let replyTo = state.replyingTo
    let linkPreview = draftLinkPreview(in: messageText)
    let mentions = MentionDraft.forSending(
      state.mentionDrafts, field: state.messageInput, trimmed: messageText)
    state.messageInput = ""
    state.replyingTo = nil
    clearLinkPreview()

    let params = SendMessageParams(
      conversationId: conversationId, content: messageText, senderId: senderDid,
      replyTo: replyTo, linkPreview: linkPreview, mentions: mentions)
    launchWithErrorHandling { [self] in
      state.messageSendingState = .loading
      do {
        state.messageSendingState = .success(try await sendMessageUseCase(params))
      } catch let cancellation as CancellationError {
        // The use case runs the send as a task of its own: leaving the chat ends this wait, not
        // the send
        throw cancellation
      } catch {
        // The use case threw before anything was stored, so no row exists to retry: the text goes
        // back to the composer and the failure is said
        log.warning("The message was not stored: \(errorTypeName(error))")
        handleError(error, showGlobalBanner: false)
        state.messageSendingState = .error(message: throwableMessage(error) ?? "An error occurred")
        restoreDraft(messageText, replyTo: replyTo, mentions: mentions)
        let isTooLong = (error as? AppError)?.kind == .validationError
        messageSource.send(isTooLong ? .errorMessageTooLong : .chatSendFailedDraftRestored)
      }
    }
  }

  /// Puts a text whose send failed before it was stored back in the composer, with its reply. If
  /// the person has typed something new meanwhile, the old text goes in front of it, so neither is
  /// lost.
  private func restoreDraft(_ text: String, replyTo: ReplyTo?, mentions: [Mention]) {
    let typed = state.mentionDrafts
    let blank = KotlinText.isBlank(state.messageInput)
    state.messageInput = blank ? text : text + "\n" + state.messageInput
    // What was typed meanwhile moves behind the restored text and its line break
    let shift = text.utf16.count + 1
    state.mentionDrafts =
      mentions
      + (blank ? [] : typed.map { Mention(start: $0.start + shift, len: $0.len, did: $0.did) })
    state.replyingTo = state.replyingTo ?? replyTo
  }

  /// The draft's link preview, while its link is still in `text`.
  func draftLinkPreview(in text: String) -> LinkPreview? {
    state.linkPreviewDraft?.preview.flatMap {
      LinkPreviewCodec.containsCodeUnits(text, $0.url) ? $0 : nil
    }
  }

  /// What Send was pressed on: the items, in selection order, the draft as typed, its caption and
  /// our DID. In a whistle thread it waits in `whistleSend` while the warnings are up, so what was
  /// confirmed is what goes, and a pick that lands meanwhile stays in the selection for the next
  /// Send.
  struct AttachmentSend {
    var items: [PendingAttachment]
    var typed: String
    var caption: String?
    var senderDid: String
  }

  /// The caption of a draft as typed: trimmed, or nil when nothing but U+0000 and whitespace is
  /// left.
  static func caption(of typed: String) -> String? {
    let trimmed = KotlinText.trim(typed)
    return MessageText.hasText(trimmed) ? trimmed : nil
  }

  /// Whether a caption is over its own limit or the chat byte budget.
  static func isCaptionTooLong(_ caption: String) -> Bool {
    KotlinText.length(caption) > AppConstants.Validation.maxMessageLength
      || MessageText.isOverChatBudget(caption)
  }

  /// Sends the pending attachments as one message, the draft as their caption
  /// (`docs/protocols/attachments.md`, "On the device" step 1). A photo whose chip has "Send as
  /// file" on becomes a file before the rows exist, and it and an animated picture carry
  /// `OutgoingAttachment.sentAsFile` (the protocol, `PendingAttachment.toOutgoing()`). The
  /// selection and the draft clear at once, as a text does; a refusal brings them back, since
  /// nothing was stored, and says why through `transientMessages`.
  ///
  /// The caption is held to its own limit here, with the draft kept, rather than being refused by
  /// the use case after the composer has cleared it.
  ///
  /// In a whistle thread the selection first passes the warnings of the protocol
  /// (`confirmWhistleSend`).
  ///
  /// With `scheduledAt` the message is scheduled for that time instead of sent; a whistle thread
  /// takes no schedule, so none of its warnings come into it.
  func sendAttachments(scheduledAt: Int64? = nil) {
    guard state.canSendMessage else {
      log.warning("Attachments not sent: the conversation takes no message now")
      return
    }
    guard state.attachAvailability == .available else {
      log.warning("Attachments not sent: \(Self.label(of: state.attachAvailability))")
      messageSource.send(.attachmentErrorNotAvailable)
      return
    }
    guard !state.viewOnceHoldsSend else {
      log.warning("Attachments not sent: view once is on for a selection that cannot be")
      return
    }
    let typed = state.messageInput
    let caption = Self.caption(of: typed)
    if let caption, Self.isCaptionTooLong(caption) {
      messageSource.send(.errorMessageTooLong)
      return
    }

    guard let conversation = state.conversation else {
      handleError(ChatStateError("Cannot send attachments: conversation not loaded"))
      return
    }
    guard let senderDid = conversation.participants.first(where: \.isCurrentUser)?.userId else {
      handleError(ChatStateError("Cannot send attachments: sender DID not found in conversation"))
      return
    }

    let send = AttachmentSend(
      items: state.pendingAttachments, typed: typed, caption: caption, senderDid: senderDid)
    if state.isWhistle {
      confirmWhistleSend(send)
      return
    }
    dispatchAttachments(send, scheduledAt: scheduledAt)
  }

  /// Hands `send` to the use case. Its items leave the selection, and the draft clears; anything
  /// that joined the selection meanwhile stays there. A refusal puts the items back ahead of it,
  /// since nothing was stored.
  private func dispatchAttachments(_ send: AttachmentSend, scheduledAt: Int64? = nil) {
    let pending = send.items
    let items = pending.map { $0.toOutgoing() }
    let sent = Set(pending.map { CodeUnitKey($0.sourceUri) })
    let viewOnce = state.viewOnce
    state.messageInput = ""
    state.pendingAttachments.removeAll { sent.contains(CodeUnitKey($0.sourceUri)) }
    state.viewOnce = false
    // No reply travels with attachments, so the pending one goes rather than staying armed for a
    // text the user did not mean to quote with
    state.replyingTo = nil
    // An attachment message carries no link preview
    clearLinkPreview()

    launchWithErrorHandling { [self] in
      do {
        _ = try await sendAttachmentsUseCase(
          SendAttachmentsParams(
            conversationId: conversationId, senderId: send.senderDid, caption: send.caption,
            items: items, viewOnce: viewOnce, scheduledAt: scheduledAt))
        if scheduledAt != nil { messageSource.send(.scheduleDone) }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // A voice note recorded meanwhile goes alone: the selection gives way to it, a
        // camera frame in it leaves memory, and a pick's copy goes
        if holdsVoice() {
          for item in pending where item.isKeptByApp {
            discardCapturedPhotoUseCase(sourceUri: item.sourceUri)
          }
          discardPicks(pending.filter { !$0.isKeptByApp }.map(\.sourceUri))
          if !Self.isValidationError(error) {
            handleError(error, showGlobalBanner: false)
          }
          messageSource.send(refusalMessage(error))
          return
        }
        // Nothing was stored: the selection comes back, each photo's "send as file" with it, and
        // so does the draft unless the user has typed on meanwhile
        state.pendingAttachments =
          pending + state.pendingAttachments.filter { !sent.contains(CodeUnitKey($0.sourceUri)) }
        // The switch comes back with its selection
        state.viewOnce = viewOnce || state.viewOnce
        if state.messageInput.isEmpty { state.messageInput = send.typed }
        if !Self.isValidationError(error) {
          handleError(error, showGlobalBanner: false)
        }
        messageSource.send(refusalMessage(error))
      }
    }
  }

  /// The protocol text for what `SendAttachmentsUseCase` refused, by the field its refusal names: a
  /// whistle thread's refusal, whichever rule it names (`AttachmentRefusal`), is "The organisation
  /// doesn't accept this file".
  func refusalMessage(_ error: any Error) -> L10nKey {
    // The refusal's kind and field only: they name a rule, never the user's content
    let refusal = (error as? AppError).flatMap(AttachmentRefusal.of)
    log.warning(
      "Send refused: \(errorTypeName(error)) \(Self.validationField(of: error) ?? "") "
        + "\(refusal?.rawValue ?? "none")")
    if let appError = error as? AppError, AttachmentRefusal.of(appError) != nil {
      return .attachmentErrorNotAccepted
    }
    switch Self.validationField(of: error) {
    case SendAttachmentsUseCase.fieldCaption: return .errorMessageTooLong
    case SendAttachmentsUseCase.fieldItems: return .attachmentErrorTooManyItems
    case SendAttachmentsUseCase.fieldConversation: return .attachmentErrorNotAvailable
    case SendAttachmentsUseCase.fieldTime: return .schedulePastTime
    default: return .attachmentErrorNotSent
    }
  }

  /// What an availability is called in a log line.
  static func label(of availability: AttachmentSendAvailability) -> String {
    switch availability {
    case .hidden: "hidden"
    case .available: "available"
    }
  }

  /// Kotlin's `error is AppError.ValidationError`.
  static func isValidationError(_ error: any Error) -> Bool {
    if case .validationError = error as? AppError { return true }
    return false
  }

  /// The `field` of an `AppError.validationError`; nil for any other error, and for one that names
  /// no field.
  static func validationField(of error: any Error) -> String? {
    guard case .validationError(_, _, let field, _) = error as? AppError else { return nil }
    return field
  }

  /// Raises the warnings `send` waits on in a whistle thread: the photo warning before the
  /// first photo the source sends there, then a sheet per document. None to show sends at once.
  /// Should the thread's sent images not be readable, the photo warning shows: a warning too many
  /// is the safe side.
  private func confirmWhistleSend(_ send: AttachmentSend) {
    if whistleSend != nil || whistleSendJob != nil { return }
    whistleSendJob = launchWithErrorHandling { [self] in
      defer { whistleSendJob = nil }
      let hasSentImage: Bool
      do {
        hasSentImage = try await hasSentWhistleImageUseCase(conversationId: conversationId)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only
        log.warning("Whistle images not read: \(errorTypeName(error))")
        hasSentImage = false
      }
      let confirmations = whistleConfirmationsFor(send.items, hasSentImage: hasSentImage)
      if confirmations.isEmpty {
        dispatchAttachments(send)
        return
      }
      whistleSend = send
      state.whistleConfirmations = confirmations
    }
  }

  /// Continue on the photo warning, or Send on a document's sheet: a document takes the sheet's
  /// name choice (`PendingAttachment.keepOriginalName`), and the next warning shows. After the
  /// last, the message goes.
  public func onWhistleWarningConfirmed() {
    guard var send = whistleSend, let shown = state.whistleConfirmation else { return }
    if shown.warning == .document {
      send.items = send.items.map { item in
        guard let source = shown.sourceUri, KotlinText.equals(item.sourceUri, source) else {
          return item
        }
        var confirmed = item
        confirmed.keepOriginalName = shown.keepOriginalName
        return confirmed
      }
    }
    let remaining = Array(state.whistleConfirmations.dropFirst())
    state.whistleConfirmations = remaining
    if !remaining.isEmpty {
      whistleSend = send
      return
    }
    whistleSend = nil
    dispatchAttachments(send)
  }

  /// Cancel on any warning, or the dismiss gesture: nothing is sent, and the selection stays as it
  /// was.
  public func onWhistleWarningDismissed() {
    whistleSend = nil
    state.whistleConfirmations = []
  }

  /// "Keep the original name" on the document sheet on screen; off by default.
  public func onKeepOriginalNameChanged(_ keep: Bool) {
    guard var shown = state.whistleConfirmation, shown.warning == .document else { return }
    shown.keepOriginalName = keep
    state.whistleConfirmations = [shown] + state.whistleConfirmations.dropFirst()
  }
}
