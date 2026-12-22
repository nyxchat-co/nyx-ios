import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// Scheduling the draft and changing a scheduled message.
extension ChatViewModel {
  /// Schedules the draft for `at` in place of sending it: the text, or the pending attachments with
  /// the draft as their caption, is stored on this device and goes at its time. It is held to the
  /// rules of a send and to a time ahead; a refusal brings the draft back, since nothing was
  /// stored, and says why through `transientMessages`.
  public func scheduleDraft(at: Int64) {
    guard state.canScheduleDraft else { return }
    if !ScheduleRules.isAcceptable(at: at, now: SystemClock().currentTimeMillis) {
      messageSource.send(.schedulePastTime)
      return
    }
    if state.hasPendingAttachments {
      sendAttachments(scheduledAt: at)
      return
    }
    let messageText = KotlinText.trim(state.messageInput)
    guard MessageText.hasText(messageText) else { return }
    if MessageText.isOverChatBudget(messageText) {
      messageSource.send(.errorMessageTooLong)
      return
    }
    guard let senderDid = state.conversation?.participants.first(where: \.isCurrentUser)?.userId
    else {
      handleError(ChatStateError("Cannot schedule message: sender DID not found in conversation"))
      return
    }

    let replyTo = state.replyingTo
    let linkPreview = draftLinkPreview(in: messageText)
    let mentions = MentionDraft.forSending(
      state.mentionDrafts, field: state.messageInput, trimmed: messageText)
    state.messageInput = ""
    state.replyingTo = nil
    clearLinkPreview()

    launchWithErrorHandling { [self] in
      do {
        _ = try await scheduleMessageUseCase(
          ScheduleMessageParams(
            conversationId: conversationId, content: messageText, senderId: senderDid, at: at,
            replyTo: replyTo, linkPreview: linkPreview, mentions: mentions))
        messageSource.send(.scheduleDone)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // Nothing was stored: the draft comes back unless the user has typed on meanwhile
        if state.messageInput.isEmpty { state.messageInput = messageText }
        state.replyingTo = state.replyingTo ?? replyTo
        // The kind and the field only: they name a rule, never the user's text
        log.warning(
          "Schedule refused: \(errorTypeName(error)) \(Self.validationField(of: error) ?? "")")
        messageSource.send(scheduleRefusal(error))
      }
    }
  }

  /// The long press on Send: the time of the draft.
  public func onScheduleDraftSheetRequested() {
    guard state.canScheduleDraft else { return }
    state.scheduleSheet = .draft
  }

  /// A tap on a scheduled bubble: its menu.
  public func onScheduledMessageClicked(_ messageId: String) {
    state.scheduleSheet = .menu(messageId)
  }

  public func onScheduledTextRequested(_ messageId: String) {
    state.scheduleSheet = .editText(messageId)
  }

  public func onScheduledTimeRequested(_ messageId: String) {
    state.scheduleSheet = .changeTime(messageId)
  }

  public func onScheduleSheetDismissed() {
    state.scheduleSheet = nil
  }

  /// Moves a scheduled message to `at`.
  public func changeScheduledTime(_ messageId: String, at: Int64) {
    changeScheduled { [rescheduleMessageUseCase] in
      try await rescheduleMessageUseCase(messageId, at: at)
    }
  }

  /// Replaces the text of a scheduled message; a message with attachments may end with no caption.
  public func saveScheduledText(_ messageId: String, text: String) {
    guard let message = state.scheduledMessage(messageId) else {
      state.scheduleSheet = nil
      messageSource.send(.scheduleErrorGone)
      return
    }
    changeScheduled { [editScheduledMessageUseCase] in
      try await editScheduledMessageUseCase(
        messageId, text: text, hasAttachments: !message.attachments.isEmpty,
        viewOnce: message.viewOnce)
    }
  }

  public func sendScheduledNow(_ messageId: String) {
    changeScheduled { [sendScheduledNowUseCase] in try await sendScheduledNowUseCase(messageId) }
  }

  public func deleteScheduled(_ messageId: String) {
    changeScheduled { [cancelScheduledMessageUseCase] in
      try await cancelScheduledMessageUseCase(messageId)
    }
  }

  /// Closes the sheet and runs `change`. A message that was sent or deleted since the menu opened
  /// says so instead of failing.
  private func changeScheduled(_ change: @escaping () async throws -> ScheduledChange) {
    state.scheduleSheet = nil
    launchWithErrorHandling { [self] in
      do {
        if try await change() == .gone { messageSource.send(.scheduleErrorGone) }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Scheduled message not changed: \(errorTypeName(error))")
        messageSource.send(scheduleRefusal(error))
      }
    }
  }

  /// The text for a refused schedule: the time when that is the rule it broke.
  private func scheduleRefusal(_ error: any Error) -> L10nKey {
    Self.validationField(of: error) == ScheduleMessageUseCase.fieldTime
      ? .schedulePastTime : .scheduleErrorNotScheduled
  }
}
