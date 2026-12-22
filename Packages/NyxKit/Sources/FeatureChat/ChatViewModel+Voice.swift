import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// Voice notes, and the chat's screen going and coming back, which the recording follows.
extension ChatViewModel {
  /// Follows whether the mediator asks for a newer build: while it does, the composer is off and a
  /// send is held, and a message queued meanwhile goes once it is lifted. Reading is untouched.
  func followUpdateRequired() {
    launchWithErrorHandling { [self] in
      for await required in observeUpdateRequired() {
        try Task.checkCancellation()
        state.isSendingHeld = required != nil
      }
    }
  }

  /// Follows the recording for the pill's time. One that ended by itself, at the 30-minute limit
  /// or because the microphone failed, is kept as if the mic had been let go.
  func observeVoiceRecording() {
    launchWithErrorHandling { [self] in
      let recordings: AsyncStream<VoiceRecordingState>
      do {
        recordings = try observeVoiceRecordingUseCase()
      } catch {
        log.warning("Voice recording stream failed: \(errorTypeName(error))")
        return
      }
      for await recording in recordings {
        try Task.checkCancellation()
        switch recording {
        case .recording(let elapsedMs, let level):
          if state.isRecordingVoice {
            state.voiceRecordingMs = elapsedMs
            let bar = Int((level.squareRoot() * Float(AttachmentUi.maxLevel)).rounded(.towardZero))
            state.voiceLevels = Array((state.voiceLevels + [bar]).suffix(Self.voiceLevelBars))
          }
        case .paused:
          break
        case .ended:
          if state.isRecordingVoice { onVoiceRecordReleased() }
        case .idle:
          break
        }
      }
    }
  }

  /// Whether a voice note is recorded, is about to be, or is held, so nothing may join the
  /// selection.
  func holdsVoice() -> Bool {
    ownsVoiceRecording || voiceDraft != nil || state.isRecordingVoice
  }

  /// The mic was pressed. The first voice note started in any whistle is held back for the
  /// warning that a voice can identify the person: the dialog is raised, the warning counts as
  /// seen, and nothing starts. Returns whether the press was held back.
  public func holdsVoicePressForWarning() -> Bool {
    guard state.isWhistle, !state.isRecordingVoice, let warning = whistleVoiceWarning else {
      return false
    }
    guard (try? warning.hasSeen()) != true else { return false }
    try? warning.markSeen()
    state.showsVoiceWarningDialog = true
    return true
  }

  /// The warning was answered, by either button or by dismissing it.
  public func onVoiceWarningDismissed() {
    state.showsVoiceWarningDialog = false
  }

  /// The mic was pressed, with the microphone granted: the recording starts, and the pill shows its
  /// time. Nothing starts where the mic is not offered (`ChatUiState.showsVoiceRecorder`: not while
  /// a pick is still being read), while a recording runs, or while the composer holds a note: there
  /// is never more than one.
  public func onVoiceRecordPressed() {
    guard state.showsVoiceRecorder, !state.isRecordingVoice else { return }
    voiceHoldHintJob?.cancel()
    state.showVoiceHoldHint = false
    launchVoice { [self] in
      if voiceDraft != nil || state.isRecordingVoice || !state.showsVoiceRecorder { return }
      voicePlayback.stop()
      ownsVoiceRecording = true
      let started = try await startVoiceRecordingUseCase()
      if started == .started {
        state.voiceRecordingMs = 0
        state.voiceCapture = state.voiceCapture.after(.press)
        return
      }
      ownsVoiceRecording = false
      log.warning("Voice recording not started: \(started.rawValue)")
      messageSource.send(
        started == .noEncoder ? .attachmentErrorPrepare : .attachmentErrorMicrophone)
    }
  }

  /// The mic was let go, or the recording has to stop (a call, the app lock, the limit, the screen
  /// leaving, a locked recording too): the note becomes the composer's pending voice note (the
  /// attachments protocol: whenever recording stops, the note is finalised). One shorter than a
  /// second was a tap, and "Hold to record" shows instead. Runs to the end even when the screen
  /// goes meanwhile, so the draft it hands over is discarded rather than lost.
  public func onVoiceRecordReleased() {
    stopRecording(send: false)
  }

  /// Send on a locked recording: it stops and its note goes out at once, with the draft as its
  /// caption.
  public func onVoiceRecordSent() {
    stopRecording(send: true)
  }

  private func stopRecording(send: Bool) {
    launchVoice { [self] in
      guard state.isRecordingVoice else { return }
      // Android's NonCancellable: a task of its own, which the screen's going does not cancel
      let release = Task { @MainActor [self] in
        let result = try await stopVoiceRecordingUseCase()
        ownsVoiceRecording = false
        state.recordingEnded()
        switch result {
        case .recorded(let draft):
          keepVoiceDraft(draft)
          if send { sendVoiceNote() }
        case .failed(let reason):
          switch reason {
          case .tooShort: showVoiceHoldHint()
          case .notPrepared: messageSource.send(.attachmentErrorPrepare)
          // Nothing ran, or the lock screen covers the chat
          case .notRecording, .locked: break
          }
        }
      }
      try await release.value
    }
  }

  /// The recording was slid towards the start edge, or deleted from the locked bar: it ends and
  /// nothing is kept.
  public func onVoiceRecordCancelled() {
    launchVoice { [self] in
      guard state.isRecordingVoice else { return }
      try discardVoiceRecordingUseCase()
      ownsVoiceRecording = false
      state.recordingEnded()
    }
  }

  /// The held mic was slid up: the recording goes on without the finger.
  public func onVoiceRecordLocked() {
    launchVoice { [self] in
      state.voiceCapture = state.voiceCapture.after(.lock)
    }
  }

  /// The pause and resume of a locked recording; the note stays one, and the time paused is not in
  /// it.
  public func onVoicePauseToggled() {
    launchVoice { [self] in
      let before = state.voiceCapture
      let next = before.after(before == .paused ? .resume : .pause)
      if next == before { return }
      try await setVoiceRecordingPausedUseCase(next == .paused)
      state.voiceCapture = next
    }
  }

  /// A voice note played to its end: the next message plays too when it is a voice note that is
  /// here, so a run of them is heard in turn. Nothing chains while a recording runs, so no
  /// received audio leaks into it, nor while the chat is out of sight.
  func playNextVoiceNote(after endedId: String) {
    guard screenVisible, !state.isRecordingVoice,
      let next = nextVoiceNote(
        in: state.sortedMessages, after: endedId, ownDid: state.currentUserDid)
    else { return }
    voicePlayback.toggle(attachmentId: next.id, kind: .voice, durationMs: next.durationMs)
  }

  /// The chat left the foreground. There is no microphone background mode for voice notes, so a
  /// recording stops here, and its note is kept like one let go.
  public func onScreenStopped() {
    screenVisible = false
    flushDraft()
    onVoiceRecordReleased()
  }

  /// The chat is on screen again. What arrived while it was not is marked read now, since a
  /// disappearing-messages timer starts at the read and must not start unseen.
  public func onScreenStarted() {
    screenVisible = true
    if state.conversation != nil && !state.messages.isEmpty {
      markUnreadMessagesAsRead(state.messages)
    }
  }

  /// The app came to the foreground. The chat is on screen again only when it is the one shown: a
  /// chat under a screen pushed over it stays mounted and gets the same news, and must stay
  /// stopped, since what arrives while it is covered is not seen.
  public func onAppBecameActive() {
    if screenShown { onScreenStarted() }
  }

  /// The chat's own screen came into view, or went out of it (a screen pushed over it, or the chat
  /// left): `onAppBecameActive()` starts it only while it is in view.
  public func onScreenShown(_ shown: Bool) {
    screenShown = shown
    if shown { onScreenStarted() } else { onScreenStopped() }
  }

  /// The play or pause on the pending voice note: it plays through the chat's one player, so a
  /// note in the list stops.
  public func onVoiceDraftPlay() {
    guard let draft = voiceDraft else { return }
    voicePlayback.toggle(attachmentId: draft.playbackId, kind: .voice, durationMs: draft.durationMs)
  }

  /// A tap or a drag on the pending voice note's track: `fraction` (0 to 1) of the way through it.
  public func onVoiceDraftSeek(_ fraction: Float) {
    guard let draft = voiceDraft else { return }
    voicePlayback.seekTo(
      attachmentId: draft.playbackId, kind: .voice, durationMs: draft.durationMs,
      fraction: fraction)
  }

  /// The pending voice note's remove button: it stops, and the draft goes, its file and its key
  /// with it.
  public func onRemoveVoiceNote() {
    guard let draft = voiceDraft else { return }
    voicePlayback.stopIfOpen(draft.playbackId)
    voiceDraft = nil
    state.pendingVoiceNote = nil
    draft.discard()
  }

  /// Holds `draft` as the composer's voice note. A note that a failed send brought back meanwhile
  /// gives way to this newer one. Nothing joins the selection while a note is recorded
  /// (`addToSelection`); should a pick be there all the same, which a voice note cannot go with,
  /// the new note is discarded and the reason said. After `onCleared()` it is discarded.
  private func keepVoiceDraft(_ draft: any VoiceNoteDraft) {
    if isCleared {
      draft.discard()
      return
    }
    if state.hasPendingAttachments {
      draft.discard()
      messageSource.send(.attachmentErrorVoiceAlone)
      return
    }
    if let replaced = voiceDraft {
      voicePlayback.stopIfOpen(replaced.playbackId)
      replaced.discard()
    }
    voiceDraft = draft
    state.pendingVoiceNote = Self.pending(draft)
  }

  /// What the chip of a held `draft` shows: its length, its playback id and its levels fitted to
  /// the bars of the strip.
  static func pending(_ draft: any VoiceNoteDraft) -> PendingVoiceNote {
    let levels = draft.waveform
    return PendingVoiceNote(
      durationMs: draft.durationMs, id: draft.playbackId,
      waveform: levels.isEmpty
        ? nil : fitWaveform(levels.map(Int.init), bars: AttachmentUi.waveformBars))
  }

  private func showVoiceHoldHint() {
    voiceHoldHintJob?.cancel()
    state.showVoiceHoldHint = true
    voiceHoldHintJob = launchWithErrorHandling { [self] in
      try await clock.sleep(for: Self.voiceHoldHint)
      state.showVoiceHoldHint = false
    }
  }

  /// Sends the pending voice note, alone, with the draft as its caption (the attachments protocol;
  /// the caption rules of `sendAttachments()`). The chip and the draft clear at once; a refusal
  /// brings them back, since nothing was stored, unless the composer holds something new by then or
  /// the note is gone, and then the note is discarded. A screen that goes before the rows are
  /// stored discards it too.
  func sendVoiceNote() {
    guard state.canSendMessage else {
      log.warning("Voice note not sent: the conversation takes no message now")
      return
    }
    guard let draft = voiceDraft else {
      log.warning("Voice note not sent: no recording is held")
      return
    }
    guard state.voiceAvailability == .available else {
      log.warning("Voice note not sent: \(Self.label(of: state.voiceAvailability))")
      messageSource.send(.attachmentErrorNotAvailable)
      return
    }
    let typed = state.messageInput
    let caption = Self.caption(of: typed)
    if let caption, Self.isCaptionTooLong(caption) {
      messageSource.send(.errorMessageTooLong)
      return
    }
    guard
      let senderDid = state.conversation?.participants.first(where: \.isCurrentUser)?.userId
    else {
      handleError(ChatStateError("Cannot send a voice note: sender DID not found in conversation"))
      return
    }

    // Closed before the send takes the file, so nothing reads it as a draft meanwhile
    voicePlayback.stopIfOpen(draft.playbackId)
    voiceDraft = nil
    state.messageInput = ""
    state.pendingVoiceNote = nil
    state.replyingTo = nil
    clearLinkPreview()

    launchWithErrorHandling { [self] in
      do {
        _ = try await sendAttachmentsUseCase(
          SendAttachmentsParams(
            conversationId: conversationId, senderId: senderDid, caption: caption, items: [],
            voiceNote: draft))
      } catch is CancellationError {
        // Does nothing once the rows took the note
        draft.discard()
        throw CancellationError()
      } catch {
        let gone =
          Self.validationField(of: error) == SendAttachmentsUseCase.fieldVoiceNote
        if gone || isCleared || voiceDraft != nil || state.isRecordingVoice
          || state.hasPendingAttachments
        {
          draft.discard()
        } else {
          voiceDraft = draft
          state.pendingVoiceNote = Self.pending(draft)
          if state.messageInput.isEmpty { state.messageInput = typed }
        }
        if !Self.isValidationError(error) {
          handleError(error, showGlobalBanner: false)
        }
        messageSource.send(refusalMessage(error))
      }
    }
  }

  /// Runs `block` after every press, release and cancel before it. A failure of the recording
  /// leaves no recording behind in the state and says the item could not be prepared.
  private func launchVoice(_ block: @escaping @MainActor () async throws -> Void) {
    let previous = voiceTail
    voiceTail = launchWithErrorHandling { [self] in
      await previous?.value
      do {
        try await block()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only
        log.warning("Voice recording failed: \(errorTypeName(error))")
        state.recordingEnded()
        messageSource.send(.attachmentErrorPrepare)
      }
    }
  }
}

extension ChatUiState {
  fileprivate mutating func recordingEnded() {
    voiceRecordingMs = nil
    voiceCapture = voiceCapture.after(.end)
    voiceLevels = []
  }
}

/// The voice note that follows `endedId` on its own: the next message of the list, which is
/// nothing but a voice note that plays now (downloaded, not failed or gone). It chains after notes
/// received only, and ends at any other message, a note still to download, or the end of the list.
func nextVoiceNote(in messages: [Message], after endedId: String, ownDid: String?) -> AttachmentUi?
{
  guard let index = messages.firstIndex(where: { $0.attachments.contains { $0.id == endedId } }),
    messages[index].senderId != ownDid, messages.indices.contains(index + 1)
  else { return nil }
  let next = messages[index + 1]
  guard next.attachments.count == 1, let item = next.attachments.first else { return nil }
  let ui = item.toAttachmentUi(
    messageId: next.id, isOwn: next.senderId == ownDid, messageStatus: next.status)
  return ui.kind == .voice && ui.actions.contains(.play) ? ui : nil
}
