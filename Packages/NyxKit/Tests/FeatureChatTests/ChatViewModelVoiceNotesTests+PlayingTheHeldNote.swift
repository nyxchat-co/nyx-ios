import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureChat

/// The tests of `ChatViewModelVoiceNotesTests` on playing the held note; fixtures.
extension ChatViewModelVoiceNotesTests {
  // MARK: Playing the held note

  @Test("should play the held note through the chat's player, by the draft's playback id")
  func playsHeldNoteByPlaybackId() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)

    vm.onVoiceDraftPlay()

    #expect(
      fixture.playback.calls == [.openPlayer(attachmentId: draft.playbackId, kind: .voice)])
    let player = fixture.mediaPlayers.first
    #expect(player?.count(.prepare) == 1)
    #expect(player?.count(.play) == 1)
    let playback = vm.state.voicePlayback
    #expect(playback?.attachmentId == draft.playbackId)
    #expect(playback?.attachmentId == vm.state.pendingVoiceNote?.id)
    #expect(playback?.durationMs == 7_000)
  }

  @Test("should close a note playing in the list when the held note is played")
  func heldNoteClosesListNote() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)
    vm.onAttachmentAction(Self.sentVoice(), .play)

    vm.onVoiceDraftPlay()

    #expect(fixture.playback.closed.count == 1)
    #expect(fixture.mediaPlayers.count == 2)
    #expect(vm.state.voicePlayback?.attachmentId == draft.playbackId)
  }

  @Test("should seek the held note and open it playing from there")
  func seeksHeldNote() async {
    let draft = Self.draft()
    let vm = await holdingNote(draft)

    vm.onVoiceDraftSeek(0.5)

    let player = fixture.mediaPlayers.first
    #expect(player?.count(.play) == 1)
    #expect(vm.state.voicePlayback?.attachmentId == draft.playbackId)
    // Where it goes is the player's, once it knows how long the note is
    player?.durationMs = 6_000
    player?.listener?.onPlaybackStateChanged(.ready)
    #expect(player?.count(.seek(toMs: 3_000)) == 1)
  }

  @Test("should play the held note at the stored speed and store the next one chosen")
  func storedSpeedAndStoringTheNext() async {
    fixture.getPlaybackSpeed.stub(2)
    let vm = await holdingNote()

    vm.onVoiceDraftPlay()
    vm.onVoiceSpeedCycle()

    #expect(fixture.mediaPlayers.first?.events.compactMap(\.speed) == [2, 1])
    #expect(fixture.setPlaybackSpeed.calls == [1])
  }

  @Test("should stop the held note playing when its chip is removed")
  func removingStopsHeldNote() async {
    let vm = await holdingNote()
    vm.onVoiceDraftPlay()

    vm.onRemoveVoiceNote()

    #expect(fixture.playback.closed.count == 1)
    #expect(vm.state.voicePlayback == nil)
  }

  @Test("should stop the held note playing when it is sent, before the send takes its file")
  func sendingStopsHeldNote() async {
    let vm = await holdingNote()
    vm.onVoiceDraftPlay()
    let closedAtSend = OSAllocatedUnfairLock<Int?>(initialState: nil)
    fixture.sendAttachments.stub(answer: { [fixture] _ in
      let closed = await fixture.playback.closed.count
      closedAtSend.withLock { $0 = closed }
      return ChatFixture.testMessage("")
    })

    vm.sendMessage()
    #expect(await settle(vm))

    // Closed before the send ran, so nothing reads the file as a draft meanwhile
    #expect(closedAtSend.withLock { $0 } == 1)
    #expect(vm.state.voicePlayback == nil)
  }

  @Test("should leave a sent note that is playing alone when the held note is removed")
  func removingLeavesSentNoteAlone() async {
    let vm = await holdingNote()
    vm.onAttachmentAction(Self.sentVoice(), .play)

    vm.onRemoveVoiceNote()

    #expect(fixture.playback.closed.isEmpty)
    #expect(vm.state.voicePlayback?.attachmentId == "sent-1")
  }

  @Test("should stop the held note playing when the screen goes")
  func leavingStopsHeldNote() async {
    let vm = await holdingNote()
    vm.onVoiceDraftPlay()

    vm.clear()

    #expect(fixture.playback.closed.count == 1)
  }

  @Test("should seek a note in the list by its own id and length, and cycle the speed for it")
  func seeksListNote() async {
    let vm = await holdingNote()

    vm.onVoiceSeek(Self.sentVoice(), 0.25)
    vm.onVoiceSpeedCycle()

    #expect(fixture.playback.calls == [.openPlayer(attachmentId: "sent-1", kind: .voice)])
    #expect(vm.state.voicePlayback?.attachmentId == "sent-1")
    #expect(vm.state.voicePlayback?.durationMs == 5_000)
    #expect(vm.state.voicePlayback?.speed == 1.5)
  }

  // MARK: Fixtures

  /// Records and lets go, the recording handing over `draft`; returns the view model holding it.
  func holdingNote(_ draft: FakeVoiceNoteDraft = ChatViewModelVoiceNotesTests.draft()) async
    -> ChatViewModel
  {
    let vm = await fixture.directViewModel()
    fixture.stopVoiceRecording.stub(.recorded(draft: draft))
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))
    vm.onVoiceRecordReleased()
    #expect(await settle(vm))
    #expect(vm.state.pendingVoiceNote == Self.held(draft))
    return vm
  }

  /// The chip a held `draft` shows: its length, its playback id and its fitted levels.
  nonisolated static func held(_ draft: FakeVoiceNoteDraft) -> PendingVoiceNote {
    PendingVoiceNote(
      durationMs: draft.durationMs, id: draft.playbackId,
      waveform: fitWaveform([10, 90, 40], bars: AttachmentUi.waveformBars))
  }

  /// A voice note already in the list, as its tile hands it to the view model.
  nonisolated static func sentVoice() -> AttachmentUi {
    var voice = ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice)
    voice.id = "sent-1"
    voice.durationMs = 5_000
    return voice
  }

  /// A held draft that counts its discards: Android's `FakeDraft`.
  nonisolated static func draft(durationMs: Int64 = 7_000) -> FakeVoiceNoteDraft {
    FakeVoiceNoteDraft(durationMs: durationMs, waveform: [10, 90, 40], paddedSize: 4_096)
  }

  nonisolated static func documentPicks() -> ClassifiedPicks {
    ClassifiedPicks(
      items: [
        ClassifiedPick(
          item: OutgoingAttachment(sourceUri: TestSources.document, kind: .file),
          displayName: "notes.pdf", size: 40_000_000)
      ],
      tooLarge: [])
  }

  /// The use case's refusal of a conversation that closed meanwhile.
  nonisolated static func closed() -> AppError {
    AppError.validationError(message: "closed", field: SendAttachmentsUseCase.fieldConversation)
  }
}
