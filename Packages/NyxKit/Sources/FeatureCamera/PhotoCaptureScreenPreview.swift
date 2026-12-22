import NyxDesignSystem
import SwiftUI

// nyx-android's `PhotoCaptureScreenPreview`: the controls over the backdrop, without a camera.
// Nyx is dark only, so Android's Light and Dark previews are one here; its RTL and large-text
// variants set the layout direction and the text size.

/// The controls on the screen's backdrop, as the previews show them.
private struct ControlsPreview: View {
  @Environment(\.nyxTheme) private var theme
  let controls: PhotoCaptureControls

  var body: some View {
    controls
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.colors.background.color)
      .nyxTheme()
  }
}

/// The photo mode with both cameras available and a failed capture's reason.
@MainActor private let photoFailed = PhotoCaptureControls(
  canFlip: true, isCapturing: false, showCaptureFailed: true, onShutterClick: {}, onFlipClick: {},
  onCloseClick: {})

/// The video mode before it records, the microphone refused: the switch, the record control and
/// the without-sound line.
@MainActor private let videoWithoutSound = PhotoCaptureControls(
  canFlip: true, isCapturing: false, showCaptureFailed: false, onShutterClick: {},
  onFlipClick: {}, onCloseClick: {}, mode: .video, videoEnabled: true, recordsWithoutSound: true)

/// A video recording, 2:07 in: the elapsed time in place of the switch, the stop square, no flip.
@MainActor private let recording = PhotoCaptureControls(
  canFlip: true, isCapturing: false, showCaptureFailed: false, onShutterClick: {},
  onFlipClick: {}, onCloseClick: {}, mode: .video, videoEnabled: true,
  recordingState: .recording(elapsedMs: 127_400))

#Preview("Photo") {
  ControlsPreview(controls: photoFailed)
}

#Preview("RTL") {
  ControlsPreview(controls: photoFailed)
    .environment(\.layoutDirection, .rightToLeft)
}

#Preview("Large text") {
  ControlsPreview(controls: photoFailed)
    .dynamicTypeSize(.xxxLarge)
}

/// One camera only, mid-capture: no flip control, the shutter dimmed.
#Preview("Capturing") {
  ControlsPreview(
    controls: PhotoCaptureControls(
      canFlip: false, isCapturing: true, showCaptureFailed: false, onShutterClick: {},
      onFlipClick: {}, onCloseClick: {}))
}

#Preview("Video") {
  ControlsPreview(controls: videoWithoutSound)
}

#Preview("Video RTL") {
  ControlsPreview(controls: videoWithoutSound)
    .environment(\.layoutDirection, .rightToLeft)
}

#Preview("Video large text") {
  ControlsPreview(controls: videoWithoutSound)
    .dynamicTypeSize(.xxxLarge)
}

#Preview("Recording") {
  ControlsPreview(controls: recording)
}

#Preview("Recording RTL") {
  ControlsPreview(controls: recording)
    .environment(\.layoutDirection, .rightToLeft)
}

#Preview("Recording large text") {
  ControlsPreview(controls: recording)
    .dynamicTypeSize(.xxxLarge)
}

/// A recording that failed: the reason above the switch.
#Preview("Record failed") {
  ControlsPreview(
    controls: PhotoCaptureControls(
      canFlip: false, isCapturing: false, showCaptureFailed: false, onShutterClick: {},
      onFlipClick: {}, onCloseClick: {}, mode: .video, videoEnabled: true, showRecordFailed: true))
}
