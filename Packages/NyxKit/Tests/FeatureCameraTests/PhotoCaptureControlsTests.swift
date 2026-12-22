import NyxL10n
import Testing

@testable import FeatureCamera

/// The in-app camera's controls in video mode (`docs/protocols/attachments.md`, "On the device"):
/// the photo/video switch only where videos are offered, read as tabs; the record control that
/// becomes a stop control while recording, waiting while the recorder starts or finishes; the
/// elapsed time read as "Recording, m:ss" in whole seconds; and the line that says a video records
/// without sound. nyx-android's `PhotoCaptureControlsTest`, case for case, over what the controls
/// hand VoiceOver and their taps.
@MainActor
@Suite
struct PhotoCaptureControlsTests {
  private func controls(
    mode: CameraMode = .video,
    videoEnabled: Bool = true,
    recordingState: VideoRecordingState = .idle,
    showRecordFailed: Bool = false,
    recordsWithoutSound: Bool = false,
    onModeChange: @escaping (CameraMode) -> Void = { _ in },
    onRecordClick: @escaping () -> Void = {},
    onAllowMicrophoneClick: @escaping () -> Void = {}
  ) -> PhotoCaptureControls {
    PhotoCaptureControls(
      canFlip: true,
      isCapturing: false,
      showCaptureFailed: false,
      onShutterClick: {},
      onFlipClick: {},
      onCloseClick: {},
      mode: mode,
      videoEnabled: videoEnabled,
      recordingState: recordingState,
      showRecordFailed: showRecordFailed,
      recordsWithoutSound: recordsWithoutSound,
      onModeChange: onModeChange,
      onRecordClick: onRecordClick,
      onAllowMicrophoneClick: onAllowMicrophoneClick)
  }

  @Test("should offer no video mode where videos are not offered")
  func noVideoMode() {
    let controls = controls(mode: .photo, videoEnabled: false)

    #expect(!controls.showsModeSwitch)
    #expect(controls.mode == .photo)
    #expect(controls.shutterLabel == "Take photo")
  }

  @Test("should switch modes by tabs that say which is selected")
  func switchesModes() {
    var chosen: [CameraMode] = []
    let controls = controls(mode: .photo, onModeChange: { chosen.append($0) })

    #expect(controls.showsModeSwitch)
    let tabs = controls.modeTabs
    #expect(tabs.map(\.label) == ["Photo", "Video"])
    #expect(tabs.map(\.selected) == [true, false])
    controls.tapMode(.video)
    #expect(chosen == [.video])
  }

  @Test("should start recording from the record control")
  func startsRecording() {
    var clicks = 0
    let controls = controls(onRecordClick: { clicks += 1 })

    #expect(controls.recordLabel == "Start recording")
    #expect(controls.recordEnabled)
    controls.tapRecord()
    #expect(clicks == 1)
    #expect(controls.showsFlip)
    #expect(controls.flipLabel == "Switch camera")
  }

  @Test(
    "should stop from the same control while recording, show the time in whole seconds and hide the switch and the flip"
  )
  func stopsWhileRecording() {
    var clicks = 0
    let controls = controls(
      recordingState: .recording(elapsedMs: 127_900), onRecordClick: { clicks += 1 })

    #expect(controls.recordingTimeLabel == "Recording, 2:07")
    #expect(controls.recordingTime == "2:07")
    #expect(!controls.showsModeSwitch)
    #expect(!controls.showsFlip)

    #expect(controls.recordLabel == "Stop recording")
    controls.tapRecord()
    #expect(clicks == 1)
  }

  @Test("should wait while the recorder starts or finishes")
  func waitsWhileBusy() {
    var clicks = 0
    let starting = controls(recordingState: .starting, onRecordClick: { clicks += 1 })
    #expect(starting.recordLabel == "Start recording")
    #expect(!starting.recordEnabled)
    starting.tapRecord()

    let stopping = controls(
      recordingState: .stopping(elapsedMs: 899_000), onRecordClick: { clicks += 1 })
    #expect(stopping.recordLabel == "Stop recording")
    #expect(!stopping.recordEnabled)
    #expect(stopping.recordingTimeLabel == "Recording, 14:59")
    stopping.tapRecord()

    #expect(clicks == 0)
  }

  @Test("should say a video records without sound, with a way to allow the microphone")
  func saysWithoutSound() {
    var asked = 0
    let controls = controls(recordsWithoutSound: true, onAllowMicrophoneClick: { asked += 1 })

    #expect(controls.showsWithoutSoundLine)
    #expect(controls.withoutSoundText == "Recording without sound")
    #expect(controls.allowMicrophoneLabel == "Allow microphone")
    controls.onAllowMicrophoneClick()
    #expect(asked == 1)
  }

  @Test("should say a recording failed")
  func saysRecordingFailed() {
    #expect(controls(showRecordFailed: true).failureText == "Couldn't record the video")
  }

  // iOS's own: what the Compose previews show and the photo mode's failure

  @Test("should say a photo failed in the photo mode, and a failed bind as a failed recording")
  func saysCaptureFailed() {
    let photo = PhotoCaptureControls(
      canFlip: false, isCapturing: false, showCaptureFailed: true, onShutterClick: {},
      onFlipClick: {}, onCloseClick: {})
    #expect(photo.failureText == "Couldn't take the photo")
    #expect(!photo.showsFlip)

    let video = PhotoCaptureControls(
      canFlip: false, isCapturing: false, showCaptureFailed: true, onShutterClick: {},
      onFlipClick: {}, onCloseClick: {}, mode: .video, videoEnabled: true)
    #expect(video.failureText == "Couldn't record the video")
    #expect(controls().failureText == nil)
  }

  @Test("should take one photo at a time, and keep the modes while one is taken")
  func capturingWaits() {
    var shots = 0
    var chosen: [CameraMode] = []
    let controls = PhotoCaptureControls(
      canFlip: true, isCapturing: true, showCaptureFailed: false, onShutterClick: { shots += 1 },
      onFlipClick: {}, onCloseClick: {}, videoEnabled: true, onModeChange: { chosen.append($0) })

    #expect(!controls.shutterEnabled)
    controls.tapShutter()
    #expect(!controls.modeSwitchEnabled)
    controls.tapMode(.video)

    #expect(shots == 0)
    #expect(chosen.isEmpty)
  }

  @Test("should hide the line about sound in the photo mode")
  func noSoundLineInPhotoMode() {
    #expect(!controls(mode: .photo, recordsWithoutSound: true).showsWithoutSoundLine)
  }
}
