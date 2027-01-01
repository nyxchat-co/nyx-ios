import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureChat

/// The composer's voice notes (`docs/protocols/attachments.md`, "On the device"): where the mic is
/// offered, the hold that records and keeps a note, the pending note and its send, and what goes
/// when the screen does. nyx-android's `ChatViewModelVoiceNotesTest`, case for case.
///
/// Android's `MutableStateFlow` of the recorder's state is a `StateValue` in the cases that push a
/// newer value, and streams end elsewhere. A `CompletableDeferred` a stub suspends on is a `TestGate`; "Hold to record" runs on
/// a `TestClock`, so no case sleeps.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelVoiceNotesTests {
  let fixture = ChatFixture()
  private let clock = TestClock()

  init() {
    fixture.clock = clock
  }

  // MARK: Where the mic is offered

  @Test(
    "should offer the mic in a direct chat whose peer receives voice notes, while the draft is empty"
  )
  func micOffered() async {
    let vm = await fixture.directViewModel()

    #expect(vm.state.voiceAvailability == .available)
    #expect(vm.state.showsVoiceRecorder)
    #expect(!vm.state.canSendDraft)

    // When text is typed, Send replaces the mic
    vm.updateMessageInput("hi")
    #expect(!vm.state.showsVoiceRecorder)
    #expect(vm.state.canSendDraft)
  }

  @Test(
    "should offer the mic in a direct chat whose peer has announced nothing, and not in a whistle thread"
  )
  func micOfferedWhateverThePeerAnnounced() async {
    let vm = await fixture.directViewModel()
    #expect(vm.state.attachAvailability == .available)
    #expect(vm.state.showsVoiceRecorder)

    // A whistle thread, as "+" is hidden there
    var whistle = ChatFixture.didConversation()
    whistle.type = .whistle
    whistle.name = "Nyx Demo Desk"
    fixture.stubConversation(whistle)
    let thread = await fixture.appearedViewModel(open: 0)
    #expect(thread.state.voiceAvailability == .hidden)
    #expect(!thread.state.showsVoiceRecorder)
  }

  @Test("should start nothing when the mic is not offered")
  func startsNothingWhenNotOffered() async {
    var whistle = ChatFixture.didConversation()
    whistle.type = .whistle
    whistle.name = "Nyx Demo Desk"
    fixture.stubConversation(whistle)
    let vm = await fixture.appearedViewModel(open: 0)

    vm.onVoiceRecordPressed()
    #expect(await settle(vm))

    #expect(fixture.startVoiceRecording.callCount == 0)
    #expect(!vm.state.isRecordingVoice)
  }

  @Test("should not offer the mic while a pick is still being read, and start nothing then")
  func noMicWhilePickIsRead() async {
    // Given a document whose provider is slow to hand it over
    let vm = await fixture.directViewModel()
    let classified = TestGate()
    fixture.classifyPickedAttachments.stub(answer: { _ in
      try await classified.wait()
      return ChatViewModelVoiceNotesTests.documentPicks()
    })
    vm.onDocumentsPicked([TestSources.document])
    #expect(await waitUntil { vm.state.isAddingAttachments })

    // When
    #expect(!vm.state.showsVoiceRecorder)
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))

    // Then nothing records, and the pick joins the selection once read
    #expect(fixture.startVoiceRecording.callCount == 0)
    classified.open()
    #expect(await settle(vm))
    #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.document])
  }

  // MARK: Press, release, cancel

  @Test(
    "should record on press, showing the time, and keep the note as the pending voice note on release"
  )
  func recordsAndKeeps() async {
    // Given
    let draft = Self.draft(durationMs: 7_400)
    let recording = StateValue<VoiceRecordingState>(.idle)
    fixture.observeVoiceRecording.stub(answer: { recording.observe() })
    let vm = await fixture.directViewModel(open: 1)
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))

    // When pressed
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))

    // Then recording, and the time follows the recorder
    #expect(vm.state.isRecordingVoice)
    #expect(vm.voiceMeter.reading == VoiceMeter.Reading())
    recording.value = .recording(elapsedMs: 3_050)
    #expect(await waitUntil { vm.voiceMeter.reading.elapsedMs == 3_050 })
    #expect(vm.state.showsVoiceRecorder)
    #expect(!vm.state.canSendDraft)

    // When let go
    vm.onVoiceRecordReleased()
    #expect(await settle(vm, open: 1))

    // Then the note is held, Send replaces the mic, and nothing was discarded
    #expect(!vm.state.isRecordingVoice)
    #expect(vm.state.pendingVoiceNote == Self.held(draft))
    #expect(!vm.state.showsVoiceRecorder)
    #expect(vm.state.canSendDraft)
    #expect(draft.discardCount == 0)
  }

  @Test("should stop only once the start it follows is done, when let go at once")
  func stopsAfterStart() async {
    // Given a start that takes its time
    let vm = await fixture.directViewModel()
    let opened = TestGate()
    let timeline = Timeline()
    fixture.startVoiceRecording.stub(answer: {
      try await opened.wait()
      timeline.record("start")
      return .started
    })
    fixture.stopVoiceRecording.stub(answer: {
      timeline.record("stop")
      return .failed(reason: .tooShort)
    })

    // When pressed and let go before the microphone opened
    vm.onVoiceRecordPressed()
    vm.onVoiceRecordReleased()
    #expect(await waitUntil { fixture.startVoiceRecording.callCount == 1 })
    #expect(fixture.stopVoiceRecording.callCount == 0)
    opened.open()
    #expect(await runCurrent(vm, clock: clock))

    // Then the stop came after the start, and the tap shows the hint
    #expect(timeline.events == ["start", "stop"])
    #expect(!vm.state.isRecordingVoice)
    #expect(vm.state.showVoiceHoldHint)
  }

  @Test("should show Hold to record for a moment after a tap")
  func holdToRecordHint() async {
    let vm = await fixture.directViewModel()
    fixture.stopVoiceRecording.stub(.failed(reason: .tooShort))

    vm.onVoiceRecordPressed()
    vm.onVoiceRecordReleased()
    // Short of the hint's own time
    #expect(await runCurrent(vm, clock: clock))
    #expect(vm.state.showVoiceHoldHint)
    #expect(vm.state.pendingVoiceNote == nil)

    // The hint goes by itself
    clock.advance(by: ChatViewModel.voiceHoldHint + .milliseconds(1))
    #expect(await advanceUntilIdle(vm, clock: clock))
    #expect(!vm.state.showVoiceHoldHint)
  }

  @Test(
    "should lock a held recording, pause and resume it through the recorder, and draw its last moments"
  )
  func locksPausesAndResumes() async {
    // Given
    let recording = StateValue<VoiceRecordingState>(.idle)
    fixture.observeVoiceRecording.stub(answer: { recording.observe() })
    let vm = await fixture.directViewModel(open: 1)
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))
    #expect(vm.state.voiceCapture == .held)

    // When the held mic is slid up, and the recorder reports a quarter of full scale
    vm.onVoiceRecordLocked()
    recording.value = .recording(elapsedMs: 1_000, level: 0.25)
    #expect(await settle(vm, open: 1))

    // Then the recording is locked, with the bar of the square root of that, of 255
    #expect(vm.state.voiceCapture == .locked)
    #expect(await waitUntil { vm.voiceMeter.reading.levels == [127] })

    // When paused and resumed
    vm.onVoicePauseToggled()
    #expect(await settle(vm, open: 1))
    #expect(vm.state.voiceCapture == .paused)
    vm.onVoicePauseToggled()
    #expect(await settle(vm, open: 1))

    // Then the recorder was told each time, and the recording is locked again
    #expect(fixture.setVoiceRecordingPaused.calls == [true, false])
    #expect(vm.state.voiceCapture == .locked)

    // When deleted
    vm.onVoiceRecordCancelled()
    #expect(await settle(vm, open: 1))

    // Then nothing of it is left
    #expect(vm.state.voiceCapture == .idle)
    #expect(vm.voiceMeter.reading == VoiceMeter.Reading())
    #expect(!vm.state.isRecordingVoice)
  }

  @Test("should chain to the next voice note, but not while recording or out of sight")
  func chainsOnlyInSight() async {
    // Given - two received notes in a row
    let notes = ["a", "b"].map { id in
      Message(
        id: id, conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
        content: "", timestamp: id == "a" ? 1 : 2, status: .delivered, type: .text,
        attachments: [
          NyxDomain.Attachment(
            id: "\(id)-item", index: 0, kind: .voice, mediaType: "audio/mp4", sniffedType: nil,
            filename: nil, size: 1_000, width: nil, height: nil, durationMs: 3_000,
            transferState: .available, transferredBytes: 0, peerFetchState: nil)
        ])
    }
    fixture.stubMessages(notes)
    let vm = await fixture.directViewModel()

    // When recording, or when the screen is stopped, nothing chains
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))
    vm.playNextVoiceNote(after: "a-item")
    vm.onVoiceRecordCancelled()
    #expect(await settle(vm))
    vm.onScreenStopped()
    vm.playNextVoiceNote(after: "a-item")
    #expect(fixture.playback.calls.isEmpty)

    // When it is on screen again, the next note plays
    vm.onScreenStarted()
    vm.playNextVoiceNote(after: "a-item")
    #expect(fixture.playback.calls == [.openPlayer(attachmentId: "b-item", kind: .voice)])
  }

  @Test("should stop the note that plays when a recording starts")
  func recordingStopsPlayback() async {
    let vm = await fixture.directViewModel()
    vm.onAttachmentAction(Self.sentVoice(), .play)
    #expect(vm.state.voicePlayback != nil)

    vm.onVoiceRecordPressed()
    #expect(await settle(vm))

    #expect(vm.state.voicePlayback == nil)
    #expect(fixture.playback.closed.count == 1)
  }

  @Test("should stop a locked recording and send its note at once from the bar's Send")
  func sendsLockedNote() async throws {
    let draft = Self.draft()
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))
    let vm = await fixture.directViewModel()
    vm.onVoiceRecordPressed()
    vm.onVoiceRecordLocked()
    #expect(await settle(vm))

    vm.onVoiceRecordSent()
    #expect(await settle(vm))

    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(fixture.sendAttachments.calls.count == 1)
    #expect((params.voiceNote as? FakeVoiceNoteDraft) === draft)
    #expect(vm.state.voiceCapture == .idle)
    #expect(vm.state.pendingVoiceNote == nil)
    #expect(draft.discardCount == 0)
  }

  @Test("should discard the recording when slid away, keeping nothing")
  func slideDiscards() async {
    let vm = await fixture.directViewModel()
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))

    vm.onVoiceRecordCancelled()
    // Lifting the finger after the cancel does nothing more
    vm.onVoiceRecordReleased()
    #expect(await settle(vm))

    #expect(fixture.discardVoiceRecording.callCount == 1)
    #expect(fixture.stopVoiceRecording.callCount == 0)
    #expect(!vm.state.isRecordingVoice)
    #expect(vm.state.pendingVoiceNote == nil)
    #expect(vm.state.showsVoiceRecorder)
  }

  @Test(
    "should say the microphone is unavailable when it does not open, and that the item could not be prepared when the encoder does not"
  )
  func microphoneFailures() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)

    // A reader that has not taken one message when the next arrives keeps only the newer.
    for (told, start) in [VoiceRecordingStart.noMicrophone, .busy, .noEncoder].enumerated() {
      fixture.startVoiceRecording.stub(start)
      vm.onVoiceRecordPressed()
      #expect(await settle(vm))
      #expect(await toasts.waitFor(count: told + 1))
    }

    #expect(
      toasts.elements == [
        .attachmentErrorMicrophone, .attachmentErrorMicrophone, .attachmentErrorPrepare,
      ])
    #expect(!vm.state.isRecordingVoice)

    // A release after a failed start stops nothing
    vm.onVoiceRecordReleased()
    #expect(await settle(vm))
    #expect(fixture.stopVoiceRecording.callCount == 0)
  }

  @Test("should say the item could not be prepared when the note was not finalised")
  func notFinalised() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    fixture.stopVoiceRecording.stub(.failed(reason: .notPrepared))

    vm.onVoiceRecordPressed()
    vm.onVoiceRecordReleased()
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorPrepare])
    #expect(vm.state.pendingVoiceNote == nil)
  }

  @Test("should keep a note that ended by itself at the limit")
  func keepsNoteEndedAtLimit() async {
    let draft = Self.draft(durationMs: 1_800_000)
    let recording = StateValue<VoiceRecordingState>(.idle)
    fixture.observeVoiceRecording.stub(answer: { recording.observe() })
    let vm = await fixture.directViewModel(open: 1)
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))

    // When the recorder stopped itself
    recording.value = .ended(elapsedMs: 1_800_000)

    // Then
    #expect(await waitUntil { vm.state.pendingVoiceNote == Self.held(draft) })
    #expect(fixture.stopVoiceRecording.callCount == 1)
  }

  @Test("should stop the recording and keep the note when the screen leaves the foreground")
  func stopsWhenScreenStops() async {
    let draft = Self.draft()
    let vm = await fixture.directViewModel()
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))

    vm.onScreenStopped()
    #expect(await settle(vm))

    #expect(!vm.state.isRecordingVoice)
    #expect(vm.state.pendingVoiceNote == Self.held(draft))
    #expect(draft.discardCount == 0)
  }

  @Test("should leave the recorder alone when the screen stops with nothing recording")
  func screenStopsWithNothingRecording() async {
    let vm = await fixture.directViewModel()

    vm.onScreenStopped()
    #expect(await settle(vm))

    #expect(fixture.stopVoiceRecording.callCount == 0)
  }

  // MARK: The pending note

  @Test("should start no second recording while a note is held")
  func noSecondRecording() async {
    let vm = await holdingNote()

    vm.onVoiceRecordPressed()
    #expect(await settle(vm))

    #expect(fixture.startVoiceRecording.callCount == 1)
  }

  @Test("should refuse a pick that lands while a recording runs, and keep the note on release")
  func refusesPickWhileRecording() async {
    // Given recording
    let draft = Self.draft()
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))
    fixture.classifyPickedAttachments.stub(Self.documentPicks())
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))
    #expect(vm.state.isRecordingVoice)

    // When a pick lands, then the mic is let go
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))
    vm.onVoiceRecordReleased()
    #expect(await settle(vm))

    // Then the note is kept alone, and the pick is what gave way; iOS's own: its copy goes
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(vm.state.pendingVoiceNote == Self.held(draft))
    #expect(draft.discardCount == 0)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorVoiceAlone])
    #expect(fixture.pickStaging.discarded == [TestSources.document])
  }

  @Test("should drop a camera frame that is kept only once a recording runs")
  func dropsFrameKeptDuringRecording() async {
    // Given the camera's frame is still being kept when the mic is pressed
    let vm = await fixture.directViewModel()
    let kept = TestGate()
    fixture.capturedPhotos.stub {
      $0.keep = { _, _ in
        try await kept.wait()
        return TestSources.capture
      }
    }
    vm.onPhotoCaptured(jpeg: Data([0xFF, 0xD8]), rotationDegrees: 0)
    #expect(await waitUntil { !fixture.capturedPhotos.calls.isEmpty })
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))

    // When
    kept.open()
    #expect(await settle(vm))

    // Then the frame leaves memory instead of joining the recording
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
    #expect(vm.state.isRecordingVoice)
  }

  @Test("should refuse a pick that lands while a note is held")
  func refusesPickWhileHeld() async {
    let vm = await holdingNote()
    let toasts = StreamLog(vm.transientMessages)
    fixture.classifyPickedAttachments.stub(Self.documentPicks())

    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))

    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(vm.state.pendingVoiceNote != nil)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorVoiceAlone])
    // iOS's own: the refused pick's copy goes
    #expect(fixture.pickStaging.discarded == [TestSources.document])
  }

  @Test("should not bring back a refused selection next to a note recorded meanwhile")
  func refusedSelectionStaysAway() async {
    // Given a selection whose send is refused only after a note was recorded
    let draft = Self.draft()
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(Self.documentPicks())
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))
    let refusal = TestGate()
    fixture.sendAttachments.stub(answer: { _ in
      try await refusal.wait()
      throw ChatViewModelVoiceNotesTests.closed()
    })
    vm.sendMessage()
    #expect(await waitUntil { fixture.sendAttachments.calls.count == 1 })
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))
    vm.onVoiceRecordReleased()
    #expect(await settle(vm, open: 1))

    // When
    refusal.open()
    #expect(await settle(vm))

    // Then the note stays alone; iOS's own: the dropped pick's copy goes
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(vm.state.pendingVoiceNote == Self.held(draft))
    #expect(draft.discardCount == 0)
    #expect(fixture.pickStaging.discarded == [TestSources.document])
  }

  @Test("should discard the note when its chip is removed, offering the mic again")
  func removingChipDiscards() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)

    vm.onRemoveVoiceNote()

    #expect(draft.discardCount == 1)
    #expect(vm.state.pendingVoiceNote == nil)
    #expect(vm.state.showsVoiceRecorder)
  }

  @Test("should open no attach sheet while a note is held, saying a voice message goes alone")
  func noAttachSheetWhileHeld() async {
    let vm = await holdingNote()
    let toasts = StreamLog(vm.transientMessages)

    vm.onAttachClicked()
    #expect(await settle(vm))

    #expect(!vm.state.showAttachSheet)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorVoiceAlone])
  }

  @Test("should send the note alone with the draft as its caption, clearing the composer")
  func sendsNoteAlone() async throws {
    // Given
    let draft = Self.draft()
    let vm = await holdingNote(draft)
    vm.updateMessageInput("  listen to this  ")

    // When
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm, clock: clock))

    // Then
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(params.conversationId == ChatFixture.conversationId)
    #expect(params.senderId == ChatFixture.ownDid)
    #expect(params.caption == "listen to this")
    #expect(params.items.isEmpty)
    #expect((params.voiceNote as? FakeVoiceNoteDraft) === draft)
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.pendingVoiceNote == nil)
    #expect(vm.state.messageInput == "")
    #expect(draft.discardCount == 0)
  }

  @Test("should clear a pending reply when the voice note is sent")
  func clearsAPendingReplyWhenTheNoteIsSent() async {
    fixture.stubMessages([ChatFixture.didMessage(id: "orig", senderId: ChatFixture.otherDid)])
    let vm = await holdingNote()
    vm.startReply("orig")
    #expect(vm.state.replyingTo?.id == "orig")

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(vm.state.replyingTo == nil)
  }

  @Test("should bring the note and the caption back when the send is refused")
  func refusedNoteComesBack() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)
    let toasts = StreamLog(vm.transientMessages)
    fixture.sendAttachments.stub(throwing: Self.closed())
    vm.updateMessageInput("caption")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm, clock: clock))

    #expect(vm.state.pendingVoiceNote == Self.held(draft))
    #expect(vm.state.messageInput == "caption")
    #expect(draft.discardCount == 0)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorNotAvailable])
  }

  @Test("should drop a note the send found gone")
  func dropsNoteFoundGone() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)
    fixture.sendAttachments.stub(
      throwing: AppError.validationError(
        message: "gone", field: SendAttachmentsUseCase.fieldVoiceNote))

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(vm.state.pendingVoiceNote == nil)
    #expect(draft.discardCount == 1)
  }

  @Test("should discard a refused note when a newer one is held by then, keeping the newer")
  func refusedNoteGivesWayToNewer() async {
    // Given the first note's send is under way
    let first = Self.draft()
    let vm = await holdingNote(first)
    let refusal = TestGate()
    fixture.sendAttachments.stub(answer: { _ in
      try await refusal.wait()
      throw ChatViewModelVoiceNotesTests.closed()
    })
    vm.sendMessage()
    #expect(await waitUntil { fixture.sendAttachments.calls.count == 1 })
    #expect(vm.state.pendingVoiceNote == nil)

    // When a second note is recorded meanwhile, then the first is refused
    let second = Self.draft(durationMs: 3_000)
    fixture.stopVoiceRecording.stub(.recorded(draft: second))
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))
    vm.onVoiceRecordReleased()
    #expect(await settle(vm, open: 1))
    refusal.open()
    #expect(await settle(vm))

    // Then
    #expect(first.discardCount == 1)
    #expect(second.discardCount == 0)
    #expect(vm.state.pendingVoiceNote == Self.held(second))

    // The newer one is the one the screen holds: it goes with it
    vm.clear()
    #expect(second.discardCount == 1)
    #expect(first.discardCount == 1)
  }

  @Test("should discard a refused note when a recording runs by then")
  func refusedNoteGivesWayToRecording() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)
    let refusal = TestGate()
    fixture.sendAttachments.stub(answer: { _ in
      try await refusal.wait()
      throw ChatViewModelVoiceNotesTests.closed()
    })
    vm.sendMessage()
    #expect(await waitUntil { fixture.sendAttachments.calls.count == 1 })
    vm.onVoiceRecordPressed()
    #expect(await settle(vm, open: 1))
    #expect(vm.state.isRecordingVoice)

    refusal.open()
    #expect(await settle(vm))

    #expect(draft.discardCount == 1)
    #expect(vm.state.pendingVoiceNote == nil)
    #expect(vm.state.isRecordingVoice)
  }

  // MARK: The screen goes

  @Test("should discard the held note when the screen goes")
  func discardsHeldNoteOnLeave() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)

    vm.clear()

    #expect(draft.discardCount == 1)
    #expect(fixture.discardVoiceRecording.callCount == 0)
  }

  @Test("should discard a note whose send is still under way when the screen goes")
  func discardsNoteUnderWayOnLeave() async {
    // Given the rows are not stored yet
    let draft = Self.draft()
    let vm = await holdingNote(draft)
    let stored = TestGate()
    fixture.sendAttachments.stub(answer: { _ in
      try await stored.wait()
      return ChatFixture.testMessage("")
    })
    vm.sendMessage()
    #expect(await waitUntil { fixture.sendAttachments.calls.count == 1 })
    #expect(draft.discardCount == 0)

    // When
    vm.clear()

    // Then
    #expect(await waitUntil { draft.discardCount == 1 })
  }

  @Test(
    "should end a recording this screen started when it goes, and discard what the stop hands over"
  )
  func endsRecordingOnLeave() async {
    // Given recording, and a stop under way when the screen goes
    let draft = Self.draft()
    let vm = await fixture.directViewModel()
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))
    let stopped = TestGate()
    fixture.stopVoiceRecording.stub(answer: {
      try await stopped.wait()
      return .recorded(draft: draft)
    })
    vm.onVoiceRecordReleased()
    #expect(await waitUntil { fixture.stopVoiceRecording.callCount == 1 })

    // When
    vm.clear()
    stopped.open()

    // Then
    #expect(await waitUntil { draft.discardCount == 1 })
    #expect(fixture.discardVoiceRecording.callCount == 1)
  }

  @Test("should leave the recorder alone when a screen that recorded nothing goes")
  func leavesRecorderAloneOnLeave() async {
    let vm = await fixture.directViewModel()

    vm.clear()

    #expect(fixture.discardVoiceRecording.callCount == 0)
  }
}
