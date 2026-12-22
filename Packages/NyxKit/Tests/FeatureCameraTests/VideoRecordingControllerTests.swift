import NyxDomain
import Testing

@testable import FeatureCamera

/// The in-app camera's video recording (`docs/protocols/attachments.md`, "On the device"): the
/// record control starts and stops, the elapsed time follows the recorder, the recording stops
/// itself short of 15 minutes, and each end hands the screen what to do with the file: keep it, or
/// delete it, saying so only when the recorder failed. nyx-android's
/// `VideoRecordingControllerTest`, case for case.
@MainActor
@Suite
struct VideoRecordingControllerTests {
  static let uri = "file:///private/var/mobile/Containers/Data/Application/A1/tmp/1.mov"

  /// A controller already recording under `uri`, `elapsedMs` in.
  private func recording(
    elapsedMs: Int64 = 0, limitMs: Int64 = VideoRecordingController.recordingLimitMs
  ) -> VideoRecordingController {
    let controller = VideoRecordingController(limitMs: limitMs)
    _ = controller.onRecordClick()
    _ = controller.onTarget(Self.uri)
    controller.onStarted()
    if elapsedMs > 0 { _ = controller.onProgress(elapsedMs) }
    return controller
  }

  @Test("should start from idle, then record once the recorder starts")
  func startsThenRecords() {
    let controller = VideoRecordingController()
    #expect(!controller.isActive)

    #expect(controller.onRecordClick() == .start)
    #expect(controller.state == .starting)
    #expect(controller.isActive)

    #expect(controller.onTarget(Self.uri))
    controller.onStarted()
    #expect(controller.state == .recording(elapsedMs: 0))
  }

  @Test("should follow the recorder's progress")
  func followsProgress() {
    let controller = recording()

    #expect(!controller.onProgress(1_500))
    #expect(controller.state == .recording(elapsedMs: 1_500))
    #expect(!controller.onProgress(127_000))
    #expect(controller.state == .recording(elapsedMs: 127_000))
  }

  @Test("should stop on the control and keep the finished file")
  func stopsOnControl() {
    let controller = recording(elapsedMs: 4_000)

    #expect(controller.onRecordClick() == .stop)
    #expect(controller.state == .stopping(elapsedMs: 4_000))

    // The recorder's last progress while it finishes, then the file
    #expect(!controller.onProgress(4_100))
    #expect(controller.state == .stopping(elapsedMs: 4_100))
    #expect(controller.onFinalized(usable: true) == .recorded(sourceUri: Self.uri))
    #expect(controller.state == .idle)
    #expect(!controller.failed)
  }

  @Test("should ignore the control while starting or stopping")
  func ignoresControlWhileBusy() {
    let controller = VideoRecordingController()
    _ = controller.onRecordClick()
    #expect(controller.onRecordClick() == .none)

    _ = controller.onTarget(Self.uri)
    controller.onStarted()
    _ = controller.onRecordClick()
    #expect(controller.onRecordClick() == .none)
    guard case .stopping = controller.state else {
      Issue.record("Expected stopping, got \(controller.state)")
      return
    }
  }

  @Test("should stop itself at the limit, short of 15 minutes, and keep the file")
  func stopsAtLimit() {
    #expect(VideoRecordingController.recordingLimitMs == MediaLimits.maxVideoDurationMs - 1_000)
    #expect(VideoRecordingController.recordingLimitMs == 899_000)
    let controller = recording(elapsedMs: 898_999)
    #expect(controller.state == .recording(elapsedMs: 898_999))

    // When - the recorder reaches the limit
    #expect(controller.onProgress(899_000))

    // Then - stopping at the limit, never shown past it
    #expect(controller.state == .stopping(elapsedMs: 899_000))
    #expect(!controller.onProgress(899_400))
    #expect(controller.state == .stopping(elapsedMs: 899_000))
    #expect(controller.onFinalized(usable: true) == .recorded(sourceUri: Self.uri))
  }

  @Test("should stop at its own limit")
  func stopsAtOwnLimit() {
    let controller = recording(limitMs: 3_000)

    #expect(!controller.onProgress(2_999))
    #expect(controller.onProgress(3_000))
  }

  @Test(
    "should fail when no file could be made, start nothing, and clear the failure on the next try")
  func failsWithoutFile() {
    let controller = VideoRecordingController()
    _ = controller.onRecordClick()

    #expect(!controller.onTarget(nil))
    #expect(controller.state == .idle)
    #expect(controller.failed)

    #expect(controller.onRecordClick() == .start)
    #expect(!controller.failed)
  }

  @Test("should fail a recording the recorder could not finish, handing its file to be deleted")
  func failsUnfinishedRecording() {
    let controller = recording(elapsedMs: 2_000)

    #expect(controller.onFinalized(usable: false) == .failed(sourceUri: Self.uri))
    #expect(controller.state == .idle)
    #expect(controller.failed)
  }

  @Test("should fail a recording the recorder refused to start")
  func failsRefusedStart() {
    let controller = VideoRecordingController()
    _ = controller.onRecordClick()
    _ = controller.onTarget(Self.uri)

    #expect(controller.onStartFailed() == .failed(sourceUri: Self.uri))
    #expect(controller.failed)
    #expect(controller.state == .idle)
  }

  @Test("should stop a recording when the screen goes and abandon its file, saying nothing")
  func abandonsOnLeave() {
    let controller = recording(elapsedMs: 6_000)

    #expect(controller.onLeave() == .stop)
    #expect(controller.state == .stopping(elapsedMs: 6_000))

    #expect(controller.onFinalized(usable: true) == .abandoned(sourceUri: Self.uri))
    #expect(!controller.failed)
    #expect(controller.state == .idle)
  }

  @Test(
    "should stop a recording when a configuration change recreates the screen and keep its file")
  func keepsOnConfigurationChange() {
    let controller = recording(elapsedMs: 40_000)

    #expect(controller.onConfigurationChange() == .stop)
    #expect(controller.state == .stopping(elapsedMs: 40_000))

    #expect(controller.onFinalized(usable: true) == .recorded(sourceUri: Self.uri))
    #expect(!controller.failed)
    #expect(controller.state == .idle)
  }

  @Test("should abandon a recording that fails after a configuration change, saying nothing")
  func abandonsFailureAfterConfigurationChange() {
    let controller = recording(elapsedMs: 40_000)
    _ = controller.onConfigurationChange()

    #expect(controller.onFinalized(usable: false) == .abandoned(sourceUri: Self.uri))
    #expect(!controller.failed)
  }

  @Test(
    "should start nothing after a configuration change, the file made meanwhile being the caller's to delete"
  )
  func startsNothingAfterConfigurationChange() {
    let controller = VideoRecordingController()
    #expect(controller.onRecordClick() == .start)

    #expect(controller.onConfigurationChange() == .none)

    #expect(!controller.onTarget(Self.uri))
    #expect(controller.state == .idle)
    #expect(controller.onRecordClick() == .none)
  }

  @Test("should abandon a recording that fails after the screen went")
  func abandonsFailureAfterLeave() {
    let controller = recording(elapsedMs: 6_000)
    _ = controller.onLeave()

    #expect(controller.onFinalized(usable: false) == .abandoned(sourceUri: Self.uri))
    #expect(!controller.failed)
  }

  @Test(
    "should start nothing once the screen went, the file made meanwhile being the caller's to delete"
  )
  func startsNothingAfterLeave() {
    let controller = VideoRecordingController()
    _ = controller.onRecordClick()
    #expect(controller.onLeave() == .none)

    #expect(!controller.onTarget(Self.uri))
    #expect(controller.state == .idle)
    #expect(!controller.failed)
    #expect(controller.onRecordClick() == .none)
  }

  @Test("should hand on nothing for a recorder event while idle")
  func nothingWhileIdle() {
    let controller = VideoRecordingController()

    #expect(controller.onFinalized(usable: true) == nil)
    #expect(!controller.onProgress(5_000))
    #expect(controller.state == .idle)
    #expect(controller.onLeave() == .none)
  }
}
