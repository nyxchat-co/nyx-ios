import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The voice bubble's speed chip and seekable track (`docs/protocols/attachments.md`, "On the
/// device"): the chip appears once the note is open and names the speed it is at; the track reads
/// as a slider a screen reader can set; the time follows the media, not the speed. nyx-android's
/// `VoiceBubbleUiTest`.
///
/// Android reads the composition's semantics tree. Here the bubble draws what `VoiceTileModel`
/// decides, and a screen reader's slider is the track's adjustable action
/// (`SeekTrackAdjustment`), which steps by a tenth where Android's slider sets any value, so each
/// case reads the model, and `VoiceBubbleLayoutTests` lays the real tile out. The chip's tap and
/// the slider's set action are the view's own closures, which `ChatViewModelVoiceNotesTests`
/// drives to the player (`onVoiceSpeedCycle`, `onVoiceSeek`).
@MainActor
@Suite
struct VoiceBubbleUiTests {
  private static let english = Locale(identifier: "en")
  private static let id = "item-1"

  @Test("should show no speed chip until the note is open")
  func noChipUntilOpen() {
    let model = Self.model(playback: nil)

    #expect(model.speedChip == nil)
    #expect(model.readout.timeText == "0:07")
  }

  @Test("should label the chip with the speed and the time in media time")
  func chipAndMediaTime() {
    let model = Self.model(
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: true, positionMs: 3_000, durationMs: 7_400, speed: 1.5))

    #expect(model.speedChip?.label == "1.5×")
    #expect(model.speedChip?.description == "Playback speed 1.5x")
    // Elapsed and total stay what the media says
    #expect(model.readout.timeText == "0:03 / 0:07")
  }

  @Test("should name the chip's speed for the tap that asks for the next one")
  func chipNamesItsSpeed() {
    let model = Self.model(
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: false, positionMs: 1_000, durationMs: 7_400))

    #expect(model.speedChip?.description == "Playback speed 1x")
    #expect(model.speedChip?.label == "1×")
  }

  @Test("should offer the track as a slider that seeks to the fraction it is set to")
  func sliderSeeks() {
    let model = Self.model(
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: true, positionMs: 3_700, durationMs: 7_400))

    #expect(model.seekEnabled)
    #expect(abs(model.readout.fraction - 0.5) < 0.001)
    // Not re-announced every tick while it plays
    #expect(model.readout.stateText == nil)
    #expect(SeekTrackAdjustment.target(from: 0.5, .increment) == 0.6)
    #expect(SeekTrackAdjustment.target(from: 0.5, .decrement) == 0.4)
  }

  @Test("should say where a paused note stands")
  func pausedStateText() {
    let model = Self.model(
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: false, positionMs: 3_700, durationMs: 7_400))

    #expect(model.readout.stateText == "0:04 / 0:07")
  }

  @Test("should expose one slider on a note with no waveform")
  func oneSliderWithoutWaveform() {
    var item = Self.voice()
    item.waveform = nil

    let model = Self.model(
      item,
      playback: PlaybackUi(
        attachmentId: Self.id, isPlaying: false, positionMs: 3_700, durationMs: 7_400))

    // The plain bar under the track is hidden from VoiceOver, so the track is the one control
    #expect(model.seekEnabled)
  }

  @Test("should offer no slider on a note with no length that is not open")
  func noSliderWithoutLength() {
    var item = Self.voice()
    item.durationMs = nil

    #expect(!Self.model(item, playback: nil).seekEnabled)
  }

  @Test("should map a position to a fraction, mirrored under RTL, and zero for no width")
  func positionToFraction() {
    #expect(abs(seekFraction(x: 25, width: 100, rtl: false) - 0.25) < 0.001)
    #expect(abs(seekFraction(x: 25, width: 100, rtl: true) - 0.75) < 0.001)
    #expect(abs(seekFraction(x: 250, width: 100, rtl: false) - 1) < 0.001)
    #expect(abs(seekFraction(x: 25, width: 0, rtl: false)) < 0.001)
  }

  @Test("should offer the slider on a note that is not open yet, at the start")
  func sliderBeforeOpen() {
    let model = Self.model(playback: nil)

    #expect(model.seekEnabled)
    #expect(abs(model.readout.fraction) < 0.001)
    #expect(SeekTrackAdjustment.target(from: model.readout.fraction, .increment) == 0.1)
  }

  @Test("should offer no slider on a note that cannot be played yet")
  func noSliderWhenNotPlayable() {
    var item = Self.voice()
    item.actions = [.download]
    item.state = .remote

    #expect(!Self.model(item, playback: nil).seekEnabled)
  }

  @Test("should offer no slider while the note is moving, and follow a finger on the track")
  func movingNoteAndDrag() {
    var item = Self.voice()
    item.progress = 0.4
    #expect(!Self.model(item, playback: nil).seekEnabled)

    // A finger held at the middle: the time follows it, in media time
    let held = VoiceTileModel.of(
      Self.voice(), playback: nil, dragFraction: 0.5, locale: Self.english)
    #expect(held.readout.timeText == "0:04 / 0:07")
    #expect(abs(held.readout.fraction - 0.5) < 0.001)
  }

  // MARK: Fixtures

  @Test("should carry the time on the duration line for a lone voice note only")
  func inlineMeta() {
    let photo = ChatFixture.attachmentUi(.available, isOwn: false, kind: .image)

    #expect(MediaSummary(items: [Self.voice()]).carriesInlineMeta)
    #expect(!MediaSummary(items: [Self.voice(), Self.voice()]).carriesInlineMeta)
    #expect(!MediaSummary(items: [photo]).carriesInlineMeta)
  }

  private static func model(_ item: AttachmentUi? = nil, playback: PlaybackUi?) -> VoiceTileModel {
    VoiceTileModel.of(item ?? voice(), playback: playback, dragFraction: nil, locale: english)
  }

  static func voice() -> AttachmentUi {
    var item = ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice)
    item.id = id
    item.durationMs = 7_400
    item.size = 40_000
    item.waveform = (0..<40).map { 20 + $0 }
    item.actions = [.play]
    item.status = nil
    return item
  }
}

/// The real voice tile laid out in a bubble's width, with the speed chip and the seekable track
/// present: that the pieces fit a phone's width and a largest-text one, and keep touch targets.
@MainActor
@Suite
struct VoiceBubbleLayoutTests {
  private static let phone = CGSize(width: 375, height: 667)

  @Test("should fit the bubble's width with the chip at the largest text size")
  func fitsAtLargestText() {
    for size in [DynamicTypeSize.large, .accessibility5] {
      let recorder = FrameRecorder()
      let playback = PlaybackUi(
        attachmentId: VoiceBubbleUiTests.voice().id, isPlaying: true, positionMs: 3_000,
        durationMs: 7_400, speed: 1.5)
      LayoutHost.layOut(
        AttachmentItems(
          media: MediaSummary(items: [VoiceBubbleUiTests.voice()]),
          onBubble: NyxPalette.dark.content, playback: playback, onAction: { _, _ in }
        )
        .frame(width: NyxDimensions.messageBubbleMaxWidth - NyxDimensions.messageBubblePadding * 2)
        .reportsFrame("tile", to: recorder)
        .environment(\.dynamicTypeSize, size)
        .nyxTheme(),
        size: Self.phone)

      let tile = recorder.frames["tile"]
      #expect(tile != nil)
      #expect((tile?.width ?? .infinity) <= NyxDimensions.messageBubbleMaxWidth)
      #expect((tile?.height ?? 0) >= NyxDimensions.minTouchTarget)
    }
  }
}
