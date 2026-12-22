import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import Observation
import UIKit

/// What the in-app camera hands back to the screen that opened it: the parameters of nyx-android's
/// `PhotoCaptureScreen`.
public struct PhotoCaptureActions {
  /// A photo was taken: its JPEG bytes as the sensor wrote them and the clockwise turn that makes
  /// them upright. The caller keeps them in memory until the item is encrypted.
  public var onCaptured: @MainActor (_ jpeg: Data, _ rotationDegrees: Int) -> Void
  /// Close, or the screen's own close after the app locked.
  public var onClose: @MainActor () -> Void
  /// Makes the file a video records into, under the app's `tmp/`; nil, or an error, when none
  /// could be made.
  public var newVideoTarget: @MainActor () async throws -> CameraVideoTarget?
  /// A finished recording, by its source URI: it joins the selection.
  public var onVideoRecorded: @MainActor (_ sourceUri: String) -> Void
  /// A recording that failed, or was under way when the screen went, by its source URI: its file
  /// is deleted.
  public var onVideoDiscarded: @MainActor (_ sourceUri: String) -> Void

  public init(
    onCaptured: @escaping @MainActor (_ jpeg: Data, _ rotationDegrees: Int) -> Void,
    onClose: @escaping @MainActor () -> Void,
    newVideoTarget: @escaping @MainActor () async throws -> CameraVideoTarget? = { nil },
    onVideoRecorded: @escaping @MainActor (_ sourceUri: String) -> Void = { _ in },
    onVideoDiscarded: @escaping @MainActor (_ sourceUri: String) -> Void = { _ in }
  ) {
    self.onCaptured = onCaptured
    self.onClose = onClose
    self.newVideoTarget = newVideoTarget
    self.onVideoRecorded = onVideoRecorded
    self.onVideoDiscarded = onVideoDiscarded
  }
}

/// What the in-app camera does, apart from its views, so that it is tested with a fake camera
/// (`docs/protocols/attachments.md`, "On the device"): the state and the effects of nyx-android's
/// `PhotoCaptureScreen` and its `CameraContent`, member by member.
///
/// - **The camera permission** is checked as the screen appears and asked at once when missing; a
///   refusal shows why it is needed (`permissionRefused`). iOS asks once, so "Allow camera" opens
///   Nyx's page in Settings, and a grant made there shows the camera once the screen is active
///   again.
/// - **The camera** is bound to the lens and the mode, one mode's output at a time, and bound again
///   whenever either changes; a failure to bind says the capture failed.
/// - **Photos** go to `PhotoCaptureActions.onCaptured` in memory.
/// - **Videos** are driven by a `VideoRecordingController`; the microphone is asked for when the
///   video mode first opens, read again whenever the screen becomes active and as each recording
///   starts (`MicrophoneAccess`). A refusal records without sound and says so, and "Allow
///   microphone" opens Settings, where iOS keeps the answer.
/// - **Leaving** (`onDisappear()`) stops a recording under way, whose file is deleted once
///   finished, and lets the camera go. The app's lock leaves the screen mounted under the lock
///   screen, so the lock leaves it the same way and closes it, as Android's lock takes the screen
///   down with the chat. A photo that arrives after either is dropped, its bytes never handed on.
/// - **Coming back** after a leave, as the chat beneath a pushed screen does when it is popped, is
///   a fresh model (`reopened(videoEnabled:)`), which checks the camera and binds it again, as
///   Android composes `PhotoCaptureScreen` afresh when the chat comes back. It keeps what Android
///   saves (`Kept`); a screen the lock took down does not come back.
///
/// Nothing it logs names a file, a device or a person: failures by their code or type only.
@MainActor
@Observable
final class PhotoCaptureModel {
  /// The user allowed the camera.
  private(set) var hasPermission = false
  /// The user refused the camera when asked.
  private(set) var permissionRefused = false

  private(set) var lens: CameraLens = .back
  private(set) var chosenMode: CameraMode = .photo
  /// The conversation takes videos.
  private(set) var videoEnabled: Bool
  /// The device has both cameras, as the last bind read.
  private(set) var hasBothCameras = false
  /// A photo is being taken.
  private(set) var isCapturing = false
  /// The last photo, or the camera's bind, failed.
  private(set) var captureFailed = false

  let controller: VideoRecordingController
  let microphone: MicrophoneAccess

  @ObservationIgnored private let camera: any CaptureCamera
  @ObservationIgnored private let microphonePermission: any MicrophonePermission
  @ObservationIgnored private let openSettings: @MainActor () -> Void
  @ObservationIgnored private let actions: PhotoCaptureActions
  @ObservationIgnored private let log: NyxLog

  /// The lens and the mode the camera is bound to, or being bound to; nil while unbound.
  @ObservationIgnored private var bound: BoundCamera?
  @ObservationIgnored private var appeared = false
  @ObservationIgnored private var left = false
  @ObservationIgnored private var audioAsked = false
  @ObservationIgnored private(set) var cameraRequest: Task<Void, Never>?
  @ObservationIgnored private(set) var microphoneRequest: Task<Void, Never>?
  /// The start of the recording under way, from its file to the recorder.
  @ObservationIgnored private(set) var recordingStart: Task<Void, Never>?
  /// The app's lock took the screen down: it does not come back (`reopened(videoEnabled:)`).
  @ObservationIgnored private var locked = false

  /// What a screen keeps from a leave to its return, as Android's `rememberSaveable` keeps it when
  /// it composes `PhotoCaptureScreen` afresh: the lens, the chosen mode, whether the microphone was
  /// asked for, and whether the user refused it.
  struct Kept: Equatable {
    var lens: CameraLens = .back
    var chosenMode: CameraMode = .photo
    var audioAsked = false
    var microphoneRefused = false
  }

  /// - Parameters:
  ///   - camera: the camera hardware, `AVCaptureCamera` in the app.
  ///   - microphonePermission: the microphone grant, as the chat's mic reads it.
  ///   - openSettings: opens Nyx's page in Settings.
  ///   - videoEnabled: whether the conversation takes videos.
  ///   - kept: what the screen kept from before a leave, nothing for a first opening.
  ///   - controller: the recording's state machine.
  ///   - log: where failures are logged.
  init(
    camera: any CaptureCamera,
    microphonePermission: any MicrophonePermission,
    openSettings: @escaping @MainActor () -> Void,
    videoEnabled: Bool,
    actions: PhotoCaptureActions,
    kept: Kept = Kept(),
    controller: VideoRecordingController = VideoRecordingController(),
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.camera = camera
    self.microphonePermission = microphonePermission
    self.openSettings = openSettings
    self.videoEnabled = videoEnabled
    self.actions = actions
    self.controller = controller
    self.log = log
    lens = kept.lens
    chosenMode = kept.chosenMode
    audioAsked = kept.audioAsked
    microphone = MicrophoneAccess(
      granted: microphonePermission.isGranted, refused: kept.microphoneRefused)
  }

  /// The mode the camera is in: a conversation that stops taking videos while the camera is up
  /// falls back to photos.
  var mode: CameraMode { videoEnabled ? chosenMode : .photo }

  /// The flip is offered on a device with both cameras, and not while a video records, so the
  /// recording keeps its camera.
  var canFlip: Bool { hasBothCameras && !controller.isActive }

  /// The screen says the video records without sound.
  var recordsWithoutSound: Bool { mode == .video && microphone.recordsWithoutSound }

  // MARK: - The screen's life

  /// The screen appeared: the camera is checked, and asked for at once when missing. Idempotent.
  func onAppear() {
    guard !appeared, !left else { return }
    appeared = true
    if camera.isAuthorized {
      hasPermission = true
      showCamera()
    } else {
      requestCamera()
    }
  }

  /// The screen is active again: a microphone or a camera granted in Settings meanwhile counts
  /// from now on.
  func onSceneActive() {
    guard appeared, !left else { return }
    microphone.onPermissionChecked(microphonePermission.isGranted)
    if !hasPermission, permissionRefused, camera.isAuthorized {
      onCameraPermissionResult(true)
    }
  }

  /// The screen went: a recording under way is stopped, and its file deleted once finished; the
  /// stop covers a recorder that started and has not reported yet as well. The camera is let go.
  func onDisappear() {
    guard !left else { return }
    left = true
    _ = controller.onLeave()
    camera.stopRecording()
    camera.unbind()
    bound = nil
  }

  /// The app locked: the screen goes, as it does when it disappears, and closes, for good.
  func onAppLocked() {
    guard !left else { return }
    locked = true
    onDisappear()
    actions.onClose()
  }

  /// The model for the screen appearing again after this one went (`onDisappear()`), as the chat
  /// beneath a pushed screen does when it is popped: a fresh one over the same camera, its
  /// recording controller new, which checks the camera and binds it again as it appears, as
  /// Android composes `PhotoCaptureScreen` afresh. It keeps the lens, the mode and the
  /// microphone's answer (`Kept`), and takes `videoEnabled` as the conversation has it now. This
  /// one still hands on, or deletes, a recording that was under way as it went. Nil while this one
  /// has not gone, and once the lock took it down.
  func reopened(videoEnabled: Bool) -> PhotoCaptureModel? {
    guard left, !locked else { return nil }
    return PhotoCaptureModel(
      camera: camera, microphonePermission: microphonePermission, openSettings: openSettings,
      videoEnabled: videoEnabled, actions: actions,
      kept: Kept(
        lens: lens, chosenMode: chosenMode, audioAsked: audioAsked,
        microphoneRefused: microphone.refused),
      controller: VideoRecordingController(limitMs: controller.limitMs), log: log)
  }

  /// The conversation started or stopped taking videos.
  func onVideoEnabledChange(_ enabled: Bool) {
    guard videoEnabled != enabled else { return }
    videoEnabled = enabled
    onLensOrModeChange()
  }

  // MARK: - The camera permission

  /// "Allow camera" after a refusal: iOS asks once, so Nyx's page in Settings.
  func onAllowCameraClick() {
    openSettings()
  }

  private func requestCamera() {
    guard cameraRequest == nil else { return }
    cameraRequest = Task { [weak self, camera] in
      let granted = await camera.requestAccess()
      guard let self else { return }
      cameraRequest = nil
      onCameraPermissionResult(granted)
    }
  }

  private func onCameraPermissionResult(_ granted: Bool) {
    guard !left else { return }
    hasPermission = granted
    permissionRefused = !granted
    if granted { showCamera() }
  }

  /// The camera content is on screen: the camera binds, and the microphone is asked for if the
  /// video mode is open.
  private func showCamera() {
    onLensOrModeChange()
  }

  // MARK: - The controls

  /// Close: the screen goes once the caller takes it down.
  func onCloseClick() {
    actions.onClose()
  }

  /// The view the preview shows the camera in.
  func makePreviewView() -> UIView {
    camera.makePreviewView()
  }

  /// The shutter: one photo at a time, in memory.
  func onShutterClick() {
    if isCapturing { return }
    isCapturing = true
    captureFailed = false
    camera.takePhoto { [weak self] result in
      self?.onPhoto(result)
    }
  }

  func onFlipClick() {
    lens = lens.flipped
    onLensOrModeChange()
  }

  /// The mode switch, ignored while a video records or a photo is being taken.
  func onModeChange(_ selected: CameraMode) {
    if controller.isActive || isCapturing { return }
    captureFailed = false
    chosenMode = selected
    onLensOrModeChange()
  }

  /// The record control: starts, or stops the recording under way.
  func onRecordClick() {
    switch controller.onRecordClick() {
    case .start: startRecording()
    case .stop: camera.stopRecording()
    case .none: break
    }
  }

  /// "Allow microphone": the request while the user has not refused it, Settings once they have,
  /// since iOS asks once.
  func onAllowMicrophoneClick() {
    if microphone.refused {
      _ = microphonePermission.openSettings()
    } else {
      requestMicrophone()
    }
  }

  // MARK: - The camera

  /// Binds the camera again when the lens or the mode changed, and asks for the microphone when
  /// the video mode opens for the first time.
  private func onLensOrModeChange() {
    guard hasPermission, !left else { return }
    let binding = BoundCamera(lens: lens, mode: mode)
    if bound != binding {
      bound = binding
      camera.bind(lens: binding.lens, mode: binding.mode) { [weak self] outcome in
        self?.onBound(outcome, for: binding)
      }
    }
    if mode == .video, !microphone.granted, !audioAsked {
      audioAsked = true
      requestMicrophone()
    }
  }

  private func onBound(_ outcome: CameraBinding, for binding: BoundCamera) {
    guard bound == binding else { return }
    switch outcome {
    case .bound(let canFlip):
      hasBothCameras = canFlip
    case .failed(let typeName):
      // The type only: a camera failure names no device detail in the log
      log.warning("Camera not bound: \(typeName)")
      captureFailed = true
    }
  }

  private func onPhoto(_ result: PhotoCaptureResult) {
    isCapturing = false
    switch result {
    case .captured(let frame):
      // The screen went meanwhile: nothing hands the photo on
      guard !left else { return }
      actions.onCaptured(frame.jpeg, frame.rotationDegrees)
    case .notJpeg:
      captureFailed = true
    case .failed(let codeName):
      log.warning("Capture failed: \(codeName)")
      captureFailed = true
    }
  }

  private func requestMicrophone() {
    guard microphoneRequest == nil else { return }
    microphoneRequest = Task { [weak self, microphonePermission] in
      let granted = await microphonePermission.request()
      guard let self else { return }
      microphoneRequest = nil
      microphone.onPermissionResult(granted)
    }
  }

  // MARK: - The recording

  private func startRecording() {
    recordingStart = Task { [self] in
      await runRecordingStart()
    }
  }

  /// Makes the file, then starts the recorder into it. The model stays alive until the recording
  /// is handed on, as the recorder's events still arrive after the screen went.
  private func runRecordingStart() async {
    let target: CameraVideoTarget?
    do {
      target = try await actions.newVideoTarget()
    } catch {
      // No file was made: nothing cancels this task, so the recording fails as for nil
      target = nil
    }
    guard controller.onTarget(target?.sourceUri), let target else {
      // Made for a screen that went meanwhile: nothing records into it
      if let target { actions.onVideoDiscarded(target.sourceUri) }
      return
    }
    // Sound only with the microphone granted, read again now; the same reading decides what the
    // screen says about sound until the recording ends
    let withSound = microphone.onRecordingStart(grantedNow: microphonePermission.isGranted)
    do {
      try camera.startRecording(
        toFilePath: target.filePath, withAudio: withSound, limitMs: controller.limitMs
      ) { [self] event in
        onRecorderEvent(event)
      }
    } catch {
      log.warning("Recording not started: \(errorTypeName(error))")
      deliver(controller.onStartFailed())
    }
  }

  private func onRecorderEvent(_ event: RecorderEvent) {
    switch event {
    case .started:
      controller.onStarted()
    case .status(let recordedMs):
      if controller.onProgress(recordedMs) { camera.stopRecording() }
    case .finalized(let usable, let codeName):
      // The code only: a cause can name the file
      if !usable { log.warning("Recording failed: \(codeName ?? "unknown")") }
      deliver(controller.onFinalized(usable: usable))
    }
  }

  /// Hands a finished recording on: kept, or deleted.
  private func deliver(_ end: RecordingEnd?) {
    guard let end else { return }
    microphone.onRecordingEnd()
    switch end {
    case .recorded(let sourceUri): actions.onVideoRecorded(sourceUri)
    case .failed(let sourceUri): if let sourceUri { actions.onVideoDiscarded(sourceUri) }
    case .abandoned(let sourceUri): actions.onVideoDiscarded(sourceUri)
    }
  }

  /// A lens with a mode, as the camera binds them.
  private struct BoundCamera: Equatable {
    let lens: CameraLens
    let mode: CameraMode
  }
}
