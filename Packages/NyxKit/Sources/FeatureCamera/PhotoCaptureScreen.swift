import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// The in-app camera (`docs/protocols/attachments.md`, "On the device"): nyx-android's
/// `PhotoCaptureScreen`. A preview with a photo mode, the photo output behind a shutter, and, where
/// the conversation takes videos (`videoEnabled`), a video mode, the movie output behind a record
/// control; a flip between the back and front cameras, and a close control.
///
/// **Photos** never touch the disk: the JPEG arrives in memory, and its bytes and the clockwise
/// turn that makes it upright go to `PhotoCaptureActions.onCaptured`; the caller keeps them in
/// memory until the item is encrypted.
///
/// **Videos** ("Camera video") are recorded raw into the file `PhotoCaptureActions.newVideoTarget`
/// makes under the app's `tmp/`, at HD, with sound only once the microphone is granted: the
/// microphone is asked for when the video mode first opens, and a refusal records without sound
/// and says so, with a way to allow it in Settings; the grant is read again whenever the screen is
/// active again and as each recording starts. The record control shows the elapsed time, and the
/// recording stops on its own just short of 15 minutes (`VideoRecordingController.recordingLimitMs`),
/// so the preparer never refuses it as too long. A finished recording goes to
/// `PhotoCaptureActions.onVideoRecorded` by its source URI; one that failed, or was under way when
/// the screen went (close, the app's lock), goes to `PhotoCaptureActions.onVideoDiscarded` so its
/// file is deleted. A recording the system cut short in the background is finished and kept.
///
/// There is no photo library, no `UIImagePickerController` and no other app's camera, which would
/// leave the original in the library and its iCloud backup.
///
/// The camera permission is asked the way the QR scanner asks it: checked on entry, asked at once
/// when missing, and a refusal shows why it is needed with a way to allow it, in Settings since
/// iOS asks once. Android's back press closes the screen; iOS has none, so the close control and
/// VoiceOver's escape gesture close it, and the edge swipe that would take the chat beneath away
/// is off while the camera is up.
///
/// The screen lets the camera go when it disappears, as it does beneath a screen pushed over the
/// chat, and binds it again when it appears again, through a fresh model, as Android composes the
/// screen afresh when the chat comes back (`appear(_:isAppLocked:videoEnabled:)`).
///
/// `isAppLocked` says whether the lock screen is up: the lock leaves this screen mounted beneath
/// it, so the lock stops the camera and a recording under way, and closes the screen.
public struct PhotoCaptureScreen: View {
  private let isAppLocked: Bool
  private let videoEnabled: Bool

  @State private var model: PhotoCaptureModel
  @Environment(\.nyxTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase

  /// - Parameters:
  ///   - camera: the camera hardware, `AVCaptureCamera` in the app.
  ///   - microphone: the microphone grant, as the chat's mic reads it.
  ///   - openSettings: opens Nyx's page in Settings, for "Allow camera" after a refusal.
  ///   - isAppLocked: whether the lock screen is up.
  ///   - videoEnabled: whether the conversation takes videos.
  ///   - actions: what the screen hands back.
  public init(
    camera: any CaptureCamera,
    microphone: any MicrophonePermission,
    openSettings: @escaping @MainActor () -> Void,
    isAppLocked: Bool,
    videoEnabled: Bool = false,
    actions: PhotoCaptureActions
  ) {
    self.isAppLocked = isAppLocked
    self.videoEnabled = videoEnabled
    _model = State(
      initialValue: PhotoCaptureModel(
        camera: camera, microphonePermission: microphone, openSettings: openSettings,
        videoEnabled: videoEnabled, actions: actions))
  }

  public var body: some View {
    let model = model
    ZStack {
      theme.colorScheme.background.color
        .ignoresSafeArea()
      if model.hasPermission {
        CameraContent(model: model)
      } else if model.permissionRefused {
        PermissionRefusedContent(
          onAllowClick: model.onAllowCameraClick, onClose: model.onCloseClick)
      }
      // The system's permission alert is up: only the backdrop until it answers
    }
    .navigationBarBackButtonHidden()
    .accessibilityAction(.escape, model.onCloseClick)
    .onAppear {
      let shown = Self.appear(self.model, isAppLocked: isAppLocked, videoEnabled: videoEnabled)
      if shown !== self.model { self.model = shown }
    }
    .onDisappear { model.onDisappear() }
    .onChange(of: isAppLocked) { _, locked in
      if locked { model.onAppLocked() }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { model.onSceneActive() }
    }
    .onChange(of: videoEnabled) { _, enabled in
      model.onVideoEnabledChange(enabled)
    }
  }

  /// The model the screen shows as it appears: `model`, or, when it went and the screen appears
  /// again, a fresh one (`PhotoCaptureModel.reopened(videoEnabled:)`). The one shown is told the
  /// screen appeared, or, while the app is locked, that it locked, which closes it.
  static func appear(
    _ model: PhotoCaptureModel, isAppLocked: Bool, videoEnabled: Bool
  ) -> PhotoCaptureModel {
    let shown = model.reopened(videoEnabled: videoEnabled) ?? model
    if isAppLocked { shown.onAppLocked() } else { shown.onAppear() }
    return shown
  }
}

/// The preview, and the controls over it, while the camera is allowed: nyx-android's
/// `CameraContent`.
private struct CameraContent: View {
  let model: PhotoCaptureModel

  var body: some View {
    let model = model
    let controller = model.controller
    ZStack {
      CameraPreview(model: model)
        .ignoresSafeArea()
      PhotoCaptureControls(
        canFlip: model.canFlip,
        isCapturing: model.isCapturing,
        showCaptureFailed: model.captureFailed,
        onShutterClick: model.onShutterClick,
        onFlipClick: model.onFlipClick,
        onCloseClick: model.onCloseClick,
        mode: model.mode,
        videoEnabled: model.videoEnabled,
        recordingState: controller.state,
        showRecordFailed: controller.failed,
        recordsWithoutSound: model.recordsWithoutSound,
        onModeChange: model.onModeChange,
        onRecordClick: model.onRecordClick,
        onAllowMicrophoneClick: model.onAllowMicrophoneClick)
    }
  }
}

/// What the camera sees, filling the screen: CameraX's `PreviewView` with `FILL_CENTER`.
private struct CameraPreview: UIViewRepresentable {
  let model: PhotoCaptureModel

  func makeUIView(context: Context) -> UIView {
    model.makePreviewView()
  }

  func updateUIView(_ uiView: UIView, context: Context) {}
}

/// The chrome over the preview: close at the top start; at the bottom centre the shutter, or in
/// the video mode the record control, with the flip control at its end, the photo/video switch
/// above them where the conversation takes videos, the elapsed time while a video records, and the
/// reason when a capture or a recording failed. Stateless, so it previews without a camera.
///
/// While a video records, the mode switch and the flip are gone, so the recording keeps its camera.
struct PhotoCaptureControls: View {
  let canFlip: Bool
  let isCapturing: Bool
  let showCaptureFailed: Bool
  let onShutterClick: () -> Void
  let onFlipClick: () -> Void
  let onCloseClick: () -> Void
  var mode: CameraMode = .photo
  var videoEnabled = false
  var recordingState: VideoRecordingState = .idle
  var showRecordFailed = false
  var recordsWithoutSound = false
  var onModeChange: (CameraMode) -> Void = { _ in }
  var onRecordClick: () -> Void = {}
  var onAllowMicrophoneClick: () -> Void = {}

  @Environment(\.nyxTheme) private var theme

  /// Whether a recording is under way, from its start to its file being finished.
  var recordingActive: Bool { recordingState != .idle }

  /// Why the last capture or recording failed, or nil.
  var failureText: String? {
    if mode == .photo && showCaptureFailed { return L10n.string(.attachmentErrorCaptureFailed) }
    if mode == .video && (showRecordFailed || showCaptureFailed) {
      return L10n.string(.attachmentErrorRecordFailed)
    }
    return nil
  }

  /// Whether the line that says a video records without sound shows.
  var showsWithoutSoundLine: Bool { mode == .video && recordsWithoutSound }

  /// The elapsed time while a video records or finishes, in whole seconds, so the time never runs
  /// ahead of the recording; nil otherwise.
  var recordingTime: String? {
    switch recordingState {
    case .recording(let elapsedMs), .stopping(let elapsedMs):
      formatPlaybackTime(elapsedMs - elapsedMs % 1_000)
    case .idle, .starting:
      nil
    }
  }

  /// What VoiceOver reads for the elapsed time: "Recording, m:ss".
  var recordingTimeLabel: String? {
    recordingTime.map { L10n.string(.contentDescCameraRecordingTime, $0) }
  }

  /// Whether the photo/video switch shows: where the conversation takes videos, while nothing
  /// records.
  var showsModeSwitch: Bool { recordingTime == nil && videoEnabled }

  /// Whether the mode chips take a tap.
  var modeSwitchEnabled: Bool { !isCapturing }

  /// The mode chips: their mode, label and whether each is the one selected.
  var modeTabs: [(mode: CameraMode, label: String, selected: Bool)] {
    [
      (.photo, L10n.string(.cameraModePhoto), mode == .photo),
      (.video, L10n.string(.cameraModeVideo), mode == .video),
    ]
  }

  /// Whether the record control shows its stop square: once the recorder started.
  var isRecording: Bool { recordingActive && recordingState != .starting }

  /// Whether the record control takes a tap: not while the recorder starts or finishes.
  var recordEnabled: Bool {
    switch recordingState {
    case .idle, .recording: true
    case .starting, .stopping: false
    }
  }

  /// The record control's spoken label.
  var recordLabel: String {
    L10n.string(isRecording ? .contentDescCameraStop : .contentDescCameraRecord)
  }

  /// Whether the shutter takes a tap: not while a photo is being taken.
  var shutterEnabled: Bool { !isCapturing }

  /// The shutter's spoken label.
  var shutterLabel: String { L10n.string(.contentDescCameraShutter) }

  /// Whether the flip shows: on a device with both cameras, while nothing records.
  var showsFlip: Bool { canFlip && !recordingActive }

  /// The flip's spoken label.
  var flipLabel: String { L10n.string(.contentDescCameraFlip) }

  /// The line that says a video records without sound, and its action's label.
  var withoutSoundText: String { L10n.string(.cameraVideoWithoutSound) }
  var allowMicrophoneLabel: String { L10n.string(.cameraAllowMicrophone) }

  /// A tap on a mode chip.
  func tapMode(_ selected: CameraMode) {
    if modeSwitchEnabled { onModeChange(selected) }
  }

  /// A tap on the record control.
  func tapRecord() {
    if recordEnabled { onRecordClick() }
  }

  /// A tap on the shutter.
  func tapShutter() {
    if shutterEnabled { onShutterClick() }
  }

  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          CameraCloseButton(onClick: onCloseClick)
          Spacer(minLength: 0)
        }
        Spacer(minLength: 0)
      }
      VStack(spacing: 0) {
        Spacer(minLength: 0)
        bottomControls
      }
      .ignoresSafeArea(edges: .bottom)
    }
  }

  private var bottomControls: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      if let failureText {
        Text(failureText)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colorScheme.error)
          .multilineTextAlignment(.center)
          // Raised by the shutter, which moves focus nowhere
          .liveRegion(failureText, .assertive)
      }

      if showsWithoutSoundLine {
        WithoutSoundLine(
          text: withoutSoundText, allowLabel: allowMicrophoneLabel,
          onAllowMicrophoneClick: onAllowMicrophoneClick)
      }

      if let recordingTime, let recordingTimeLabel {
        RecordingTime(shown: recordingTime, label: recordingTimeLabel)
      } else if showsModeSwitch {
        CameraModeSwitch(tabs: modeTabs, enabled: modeSwitchEnabled, onSelect: tapMode)
      }

      ZStack {
        if mode == .video {
          RecordButton(
            isRecording: isRecording, enabled: recordEnabled, label: recordLabel, onClick: tapRecord
          )
        } else {
          ShutterButton(enabled: shutterEnabled, label: shutterLabel, onClick: tapShutter)
        }
        if showsFlip {
          HStack(spacing: 0) {
            Spacer(minLength: 0)
            NyxIconButton(size: NyxDimensions.minTouchTarget, action: onFlipClick) {
              NyxIconView(
                icon: .cameraRotate, size: NyxDimensions.iconSizeMedium, label: flipLabel
              )
              .foregroundStyle(theme.colorScheme.onBackground)
            }
          }
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, NyxDimensions.paddingXLarge)
    }
    .frame(maxWidth: .infinity)
    .padding(.top, NyxDimensions.paddingLarge)
    .padding(.bottom, NyxDimensions.cameraControlsBottomPadding)
    .background(theme.colorScheme.background.copy(alpha: AttachmentDefaults.cameraScrimAlpha))
  }
}

/// The close control at the top start, under the status bar.
private struct CameraCloseButton: View {
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    NyxIconButton(size: NyxDimensions.minTouchTarget, action: onClick) {
      NyxIconView(
        icon: .x, size: NyxDimensions.iconSizeMedium,
        label: L10n.string(.contentDescCameraClose)
      )
      .foregroundStyle(theme.colorScheme.onBackground)
    }
    .padding(NyxDimensions.paddingMedium)
  }
}

/// The photo/video switch: two chips styled as the selection strip's, read as tabs.
private struct CameraModeSwitch: View {
  let tabs: [(mode: CameraMode, label: String, selected: Bool)]
  let enabled: Bool
  let onSelect: (CameraMode) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      ForEach(tabs, id: \.mode) { tab in
        Button {
          onSelect(tab.mode)
        } label: {
          Text(tab.label)
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(
                alpha: tab.selected ? 1 : AttachmentDefaults.supportingAlpha)
            )
            .padding(.horizontal, NyxDimensions.paddingMedium)
            .frame(minHeight: NyxDimensions.minTouchTarget)
            .background(
              theme.colorScheme.onBackground.copy(
                alpha: tab.selected
                  ? AttachmentDefaults.chipSelectedAlpha : AttachmentDefaults.chipAlpha),
              in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(NyxPressStyle(shape: AnyShape(Capsule())))
        .disabled(!enabled)
        // `selectable` with Role.Tab: the action and the selected state, as a tab bar's tabs
        .accessibilityAddTraits(tab.selected ? [.isButton, .isSelected] : .isButton)
      }
    }
  }
}

/// The elapsed time of a recording, `m:ss`, beside a red dot; read as "Recording, m:ss".
private struct RecordingTime: View {
  let shown: String
  let label: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      Circle()
        .fill(theme.colors.errorText.color)
        .frame(
          width: NyxDimensions.cameraRecordingDotSize, height: NyxDimensions.cameraRecordingDotSize)
      Text(shown)
        .nyxTextStyle(NyxTypography.bodyLarge)
        .foregroundStyle(theme.colorScheme.onBackground)
    }
    .frame(minHeight: NyxDimensions.minTouchTarget)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }
}

/// The microphone was refused: the video has no sound, and the microphone can be allowed.
private struct WithoutSoundLine: View {
  let text: String
  let allowLabel: String
  let onAllowMicrophoneClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      Text(text)
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: AttachmentDefaults.supportingAlpha))
      Button(action: onAllowMicrophoneClick) {
        Text(allowLabel)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.content)
          .frame(minWidth: NyxDimensions.minTouchTarget, minHeight: NyxDimensions.minTouchTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
    }
    .padding(.horizontal, NyxDimensions.paddingMedium)
  }
}

/// The shutter: a ring with a disc inside, dimmed while a capture is in flight.
private struct ShutterButton: View {
  let enabled: Bool
  let label: String
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Button(action: onClick) {
      Circle()
        .fill(
          theme.colorScheme.onBackground.copy(alpha: enabled ? 1 : AttachmentDefaults.disabledAlpha)
            .color
        )
        .frame(
          width: NyxDimensions.cameraShutterInnerSize, height: NyxDimensions.cameraShutterInnerSize
        )
        .frame(width: NyxDimensions.cameraShutterSize, height: NyxDimensions.cameraShutterSize)
        .overlay {
          Circle()
            .strokeBorder(
              theme.colorScheme.onBackground.color, lineWidth: NyxDimensions.borderWidthThick)
        }
        .contentShape(Circle())
    }
    .buttonStyle(NyxPressStyle(shape: AnyShape(Circle())))
    .disabled(!enabled)
    .accessibilityLabel(label)
  }
}

/// The record control: the shutter's ring around a red disc, which becomes a stop square while it
/// records; dimmed while the recorder starts or finishes.
private struct RecordButton: View {
  let isRecording: Bool
  let enabled: Bool
  let label: String
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let fill = theme.colors.errorText.copy(alpha: enabled ? 1 : AttachmentDefaults.disabledAlpha)
      .color
    Button(action: onClick) {
      ZStack {
        if isRecording {
          RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusMedium)
            .fill(fill)
            .frame(
              width: NyxDimensions.cameraRecordStopSize, height: NyxDimensions.cameraRecordStopSize)
        } else {
          Circle()
            .fill(fill)
            .frame(
              width: NyxDimensions.cameraShutterInnerSize,
              height: NyxDimensions.cameraShutterInnerSize)
        }
      }
      .frame(width: NyxDimensions.cameraShutterSize, height: NyxDimensions.cameraShutterSize)
      .overlay {
        Circle()
          .strokeBorder(
            theme.colorScheme.onBackground.color, lineWidth: NyxDimensions.borderWidthThick)
      }
      .contentShape(Circle())
    }
    .buttonStyle(NyxPressStyle(shape: AnyShape(Circle())))
    .disabled(!enabled)
    .accessibilityLabel(label)
  }
}

/// The camera was refused: why it is needed, a way to allow it, and the close control.
private struct PermissionRefusedContent: View {
  let onAllowClick: () -> Void
  let onClose: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    ZStack {
      VStack(spacing: NyxDimensions.spacingLarge) {
        Text(L10n.string(.cameraPermissionMessage))
          .nyxTextStyle(NyxTypography.bodyLarge)
          .foregroundStyle(theme.colorScheme.onBackground)
          .multilineTextAlignment(.center)
        GlassButton(
          L10n.string(.qrPermissionAllowCamera),
          size: .small,
          icon: nil,
          action: onAllowClick
        )
      }
      .padding(.horizontal, NyxDimensions.screenPaddingHorizontal)
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      VStack(spacing: 0) {
        HStack(spacing: 0) {
          CameraCloseButton(onClick: onClose)
          Spacer(minLength: 0)
        }
        Spacer(minLength: 0)
      }
    }
  }
}
