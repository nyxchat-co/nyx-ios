import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import UIKit

@testable import FeatureCamera

/// A `CaptureCamera` a test drives: what it answers for the permission, how a bind ends, and the
/// photos and recordings it was asked for, whose outcomes the test hands back.
@MainActor
final class FakeCaptureCamera: CaptureCamera {
  /// One recording the screen started.
  struct Recording {
    let filePath: String
    let withAudio: Bool
    let limitMs: Int64
    let onEvent: @MainActor (RecorderEvent) -> Void
  }

  struct StartRefused: Error {}

  var isAuthorized: Bool
  /// What the system answers when asked for the camera.
  var accessAnswer: Bool
  /// How a bind ends, at once; nil leaves it pending.
  var bindOutcome: CameraBinding? = .bound(canFlip: true)
  /// What starting a recording throws, if anything.
  var startError: (any Error)?

  private(set) var accessRequests = 0
  private(set) var binds: [(lens: CameraLens, mode: CameraMode)] = []
  private(set) var unbinds = 0
  private(set) var photoRequests = 0
  private(set) var recordings: [Recording] = []
  private(set) var stops = 0
  private var photoCompletions: [@MainActor (PhotoCaptureResult) -> Void] = []

  init(isAuthorized: Bool = true, accessAnswer: Bool = true) {
    self.isAuthorized = isAuthorized
    self.accessAnswer = accessAnswer
  }

  func requestAccess() async -> Bool {
    accessRequests += 1
    if accessAnswer { isAuthorized = true }
    return accessAnswer
  }

  func bind(
    lens: CameraLens, mode: CameraMode, completion: @escaping @MainActor (CameraBinding) -> Void
  ) {
    binds.append((lens, mode))
    if let bindOutcome { completion(bindOutcome) }
  }

  func unbind() {
    unbinds += 1
  }

  func takePhoto(completion: @escaping @MainActor (PhotoCaptureResult) -> Void) {
    photoRequests += 1
    photoCompletions.append(completion)
  }

  /// Ends the oldest photo in flight with `result`.
  func completePhoto(_ result: PhotoCaptureResult) {
    guard !photoCompletions.isEmpty else { return }
    photoCompletions.removeFirst()(result)
  }

  func startRecording(
    toFilePath filePath: String, withAudio: Bool, limitMs: Int64,
    onEvent: @escaping @MainActor (RecorderEvent) -> Void
  ) throws {
    if let startError { throw startError }
    recordings.append(
      Recording(filePath: filePath, withAudio: withAudio, limitMs: limitMs, onEvent: onEvent))
  }

  /// Hands `event` to the last recording.
  func emit(_ event: RecorderEvent) {
    recordings.last?.onEvent(event)
  }

  func stopRecording() {
    stops += 1
  }

  func makePreviewView() -> UIView {
    UIView()
  }
}

/// What `PhotoCaptureModel` hands back, recorded.
@MainActor
final class RecordedCaptureActions {
  /// The file the next recording gets, nil when none could be made.
  var target: CameraVideoTarget? = CameraVideoTarget(
    sourceUri: CameraFixture.sourceUri, filePath: CameraFixture.filePath)
  /// What making the file throws, if anything.
  var targetError: (any Error)?
  /// Holds the file back until `releaseTarget()`, as a slow file system would.
  var holdsTarget = false

  private(set) var captured: [(jpeg: Data, rotationDegrees: Int)] = []
  private(set) var closes = 0
  private(set) var targetRequests = 0
  private(set) var recorded: [String] = []
  private(set) var discarded: [String] = []
  private(set) var settingsOpened = 0
  private var heldTarget: CheckedContinuation<Void, Never>?

  /// Whether a file is being made and held back.
  var isHoldingTarget: Bool { heldTarget != nil }

  func releaseTarget() {
    heldTarget?.resume()
    heldTarget = nil
  }

  var actions: PhotoCaptureActions {
    PhotoCaptureActions(
      onCaptured: { [unowned self] jpeg, rotation in captured.append((jpeg, rotation)) },
      onClose: { [unowned self] in closes += 1 },
      newVideoTarget: { [unowned self] in
        targetRequests += 1
        if holdsTarget {
          await withCheckedContinuation { heldTarget = $0 }
        }
        if let targetError { throw targetError }
        return target
      },
      onVideoRecorded: { [unowned self] in recorded.append($0) },
      onVideoDiscarded: { [unowned self] in discarded.append($0) })
  }

  func openSettings() {
    settingsOpened += 1
  }
}

/// The camera screen's model over the fakes, with its log lines recorded.
@MainActor
struct CameraFixture {
  nonisolated static let filePath = "/private/var/mobile/Containers/Data/Application/A1/tmp/1.mov"
  nonisolated static let sourceUri = "file://\(filePath)"

  let camera: FakeCaptureCamera
  let microphone: FakeMicrophonePermission
  let actions: RecordedCaptureActions
  let logs: RecordingLogSink
  let model: PhotoCaptureModel

  init(
    camera: FakeCaptureCamera = FakeCaptureCamera(),
    microphone: FakeMicrophonePermission = FakeMicrophonePermission(isGranted: true),
    videoEnabled: Bool = true
  ) {
    let actions = RecordedCaptureActions()
    let logs = RecordingLogSink()
    self.camera = camera
    self.microphone = microphone
    self.actions = actions
    self.logs = logs
    model = PhotoCaptureModel(
      camera: camera, microphonePermission: microphone,
      openSettings: { actions.openSettings() }, videoEnabled: videoEnabled,
      actions: actions.actions, log: NyxLog(.attachments, sink: logs, debugLevelsEnabled: true))
  }

  /// The model on screen in the video mode, the camera bound, the microphone's request answered.
  func inVideoMode() async -> PhotoCaptureModel {
    model.onAppear()
    model.onModeChange(.video)
    await model.microphoneRequest?.value
    return model
  }

  /// A recording under way, started from the record control, its recorder started.
  func recording() async -> PhotoCaptureModel {
    let model = await inVideoMode()
    model.onRecordClick()
    await model.recordingStart?.value
    camera.emit(.started)
    return model
  }
}
