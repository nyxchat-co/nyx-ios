import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The held voice note's player in the composer's strip (`docs/protocols/attachments.md`, "On the
/// device"): a play or pause control, the track as a slider a screen reader can adjust, the time in
/// media time, the speed chip once it is open, and the remove button; with no play callback it
/// stays the label-only chip. nyx-android's `PendingVoiceNotePlayerUiTest`, read from the models
/// the strip draws (`PendingVoiceNotePlayerModel`, `SelectionStripModel`) as `VoiceBubbleUiTests`
/// reads the bubble's; the taps on Play, the chip and Remove are the view's own closures, which
/// `ChatViewModelVoiceNotesTests` takes to the player and the draft.
@MainActor
@Suite
struct PendingVoiceNotePlayerUiTests {
  private static let id = "draft-1"
  private static let note = PendingVoiceNote(
    durationMs: 7_400, id: id, waveform: (0..<40).map { 20 + $0 })

  @Test(
    "should size the player to the strip less its padding, and to nothing for an unbounded strip",
    arguments: [
      (CGFloat(400), 400 - NyxDimensions.paddingSmall * 2),
      (CGFloat(0), CGFloat(0)),
      (CGFloat(4), CGFloat(0)),
      (CGFloat.infinity, CGFloat(0)),
      (CGFloat.nan, CGFloat(0)),
    ])
  func playerWidth(container: CGFloat, expected: CGFloat) {
    #expect(PendingVoiceNotePlayerModel.playerWidth(in: container) == expected)
  }

  @Test("should offer Play with the length and no speed chip before it is opened")
  func playBeforeOpen() {
    let model = Self.model(playback: nil)

    #expect(model.playLabel == "Play")
    #expect(model.readout.timeText == "0:07")
    #expect(model.speedChip == nil)
    #expect(model.seekEnabled)
    #expect(abs(model.readout.fraction) < 0.001)
  }

  @Test("should offer Pause and the speed while it plays, without announcing every tick")
  func pauseWhilePlaying() {
    let model = Self.model(
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: true, positionMs: 3_700, durationMs: 7_400, speed: 1.5))

    #expect(model.playLabel == "Pause")
    #expect(model.speedChip?.label == "1.5×")
    #expect(abs(model.readout.fraction - 0.5) < 0.001)
    #expect(model.readout.stateText == nil)
  }

  @Test("should say where a paused note stands, in media time")
  func pausedInMediaTime() {
    let model = Self.model(
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: false, positionMs: 3_700, durationMs: 7_400, speed: 2))

    #expect(model.playLabel == "Play")
    #expect(model.readout.stateText == "0:04 / 0:07")
  }

  @Test("should seek to the fraction the track is set to")
  func seeksToFraction() {
    let model = Self.model(playback: nil)

    #expect(model.seekEnabled)
    #expect(SeekTrackAdjustment.target(from: model.readout.fraction, .increment) == 0.1)
  }

  @Test("should name the speed on the chip for the tap that asks for the next one")
  func chipNamesItsSpeed() {
    let model = Self.model(
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: false, positionMs: 0, durationMs: 7_400))

    #expect(model.speedChip?.description == "Playback speed 1x")
  }

  @Test("should name the remove button for the note")
  func removeLabel() {
    #expect(Self.model(playback: nil).removeLabel == "Remove Voice message 0:07")
  }

  @Test("should stay a label with no player when nothing plays it")
  func labelWithoutPlayer() {
    let labelOnly = SelectionStripModel(
      items: [], voiceNote: Self.note, offersSendAsFile: true, openSourceUri: nil)
    #expect(labelOnly.chips.map(\.label) == ["Voice message 0:07"])

    // With a play callback the strip draws the player in its place
    let player = SelectionStripModel(
      items: [], voiceNote: Self.note, offersSendAsFile: true, openSourceUri: nil,
      playsVoiceNote: true)
    #expect(player.chips.isEmpty)
  }

  @Test("should follow a finger on the track, and play a note whose length the descriptor gives")
  func followsAFinger() {
    let model = PendingVoiceNotePlayerModel(
      note: Self.note, playback: nil, dragFraction: 0.5, locale: Locale(identifier: "en"))

    #expect(model.readout.timeText == "0:04 / 0:07")

    var empty = Self.note
    empty.durationMs = 0
    #expect(
      !PendingVoiceNotePlayerModel(
        note: empty, playback: nil, dragFraction: nil, locale: Locale(identifier: "en")
      ).seekEnabled)
  }

  @Test("should narrow the playback to the pending note by its id")
  func narrowsPlayback() {
    var state = ChatUiState()
    state.pendingVoiceNote = Self.note
    let own = PlaybackUi(
      attachmentId: Self.id, isPlaying: true, positionMs: 1_000, durationMs: 7_400)
    state.voicePlayback = own
    #expect(state.pendingVoicePlayback == own)

    // A sent note playing in the list is not this note's
    state.voicePlayback = PlaybackUi(
      attachmentId: "sent-1", isPlaying: true, positionMs: 1_000, durationMs: 5_000)
    #expect(state.pendingVoicePlayback == nil)

    state.pendingVoiceNote = nil
    state.voicePlayback = own
    #expect(state.pendingVoicePlayback == nil)
  }

  private static func model(playback: PlaybackUi?) -> PendingVoiceNotePlayerModel {
    PendingVoiceNotePlayerModel(
      note: note, playback: playback, dragFraction: nil, locale: Locale(identifier: "en"))
  }
}

/// The strip with a playing voice note, laid out at a phone's width and at the largest text size.
@MainActor
@Suite
struct PendingVoiceNotePlayerLayoutTests {
  private static let phone = CGSize(width: 375, height: 667)

  @Test("should fit the strip's width with the chip at the largest text size")
  func fitsAtLargestText() {
    for size in [DynamicTypeSize.large, .accessibility5] {
      let recorder = FrameRecorder()
      let note = PendingVoiceNote(durationMs: 7_400, id: "draft-1", waveform: (0..<40).map { $0 })
      LayoutHost.layOut(
        AttachmentSelectionStrip(
          items: [], onRemove: { _ in }, onSendAsFileChange: { _, _ in }, voiceNote: note,
          voicePlayback: PlaybackUi(
            attachmentId: "draft-1", isPlaying: true, positionMs: 3_000, durationMs: 7_400,
            speed: 2),
          onVoicePlay: {}
        )
        .reportsFrame("strip", to: recorder)
        .environment(\.dynamicTypeSize, size)
        .nyxTheme(),
        size: Self.phone)

      let strip = recorder.frames["strip"]
      #expect(strip != nil)
      #expect((strip?.width ?? .infinity) <= Self.phone.width)
      #expect((strip?.height ?? 0) >= NyxDimensions.minTouchTarget)
    }
  }
}
