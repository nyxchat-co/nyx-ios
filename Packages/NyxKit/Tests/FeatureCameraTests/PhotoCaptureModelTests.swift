import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureCamera

/// What nyx-android's `PhotoCaptureScreen` and its `CameraContent` do, which Android checks on a
/// device only, over a fake camera (`docs/protocols/attachments.md`, "On the device"): the
/// permission asked at once and Settings after a refusal; one mode's output bound at a time, again
/// on a flip or a mode change; photos handed on in memory, one at a time; the microphone asked when
/// the video mode first opens; a recording into the file made for it, kept, deleted when it failed
/// or when the screen went; the screen's return, which binds the camera again; and the app's lock,
/// which takes the screen down. Failures are logged by their code or type only.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PhotoCaptureModelTests {
  // MARK: The camera permission

  @Test("should ask for the camera at once when it is not allowed, and show it once it is")
  func asksForCamera() async {
    let fixture = CameraFixture(camera: FakeCaptureCamera(isAuthorized: false, accessAnswer: true))
    let model = fixture.model

    model.onAppear()
    #expect(!model.hasPermission)
    #expect(!model.permissionRefused)
    await model.cameraRequest?.value

    #expect(fixture.camera.accessRequests == 1)
    #expect(model.hasPermission)
    #expect(fixture.camera.binds.map(\.lens) == [.back])
    #expect(fixture.camera.binds.map(\.mode) == [.photo])
  }

  @Test("should show why the camera is needed after a refusal, and open Settings to allow it")
  func refusalOpensSettings() async {
    let fixture = CameraFixture(camera: FakeCaptureCamera(isAuthorized: false, accessAnswer: false))
    let model = fixture.model

    model.onAppear()
    await model.cameraRequest?.value
    #expect(model.permissionRefused)
    #expect(!model.hasPermission)
    #expect(fixture.camera.binds.isEmpty)

    model.onAllowCameraClick()

    #expect(fixture.actions.settingsOpened == 1)
    #expect(fixture.camera.accessRequests == 1)
  }

  @Test("should show the camera once it is allowed in Settings and the screen is active again")
  func grantInSettingsShowsCamera() async {
    let fixture = CameraFixture(camera: FakeCaptureCamera(isAuthorized: false, accessAnswer: false))
    let model = fixture.model
    model.onAppear()
    await model.cameraRequest?.value

    fixture.camera.isAuthorized = true
    model.onSceneActive()

    #expect(model.hasPermission)
    #expect(!model.permissionRefused)
    #expect(fixture.camera.binds.count == 1)
  }

  @Test("should check the camera once, however often the screen appears")
  func appearsOnce() {
    let fixture = CameraFixture()

    fixture.model.onAppear()
    fixture.model.onAppear()

    #expect(fixture.camera.binds.count == 1)
    #expect(fixture.camera.accessRequests == 0)
  }

  // MARK: The camera

  @Test("should bind the back camera for photos, and bind again on a flip or a mode change")
  func bindsByLensAndMode() {
    let fixture = CameraFixture()
    let model = fixture.model
    model.onAppear()
    #expect(model.canFlip)

    model.onFlipClick()
    model.onModeChange(.video)
    model.onModeChange(.video)

    #expect(fixture.camera.binds.map(\.lens) == [.back, .front, .front])
    #expect(fixture.camera.binds.map(\.mode) == [.photo, .photo, .video])
  }

  @Test("should offer no flip on a device with one camera")
  func noFlipWithOneCamera() {
    let camera = FakeCaptureCamera()
    camera.bindOutcome = .bound(canFlip: false)
    let fixture = CameraFixture(camera: camera)

    fixture.model.onAppear()

    #expect(!fixture.model.canFlip)
  }

  @Test("should say the capture failed when the camera cannot be bound, logging the type only")
  func bindFailure() {
    let camera = FakeCaptureCamera()
    camera.bindOutcome = .failed(typeName: "NoCamera")
    let fixture = CameraFixture(camera: camera)

    fixture.model.onAppear()

    #expect(fixture.model.captureFailed)
    #expect(fixture.logs.messages(at: .warning) == ["Camera not bound: NoCamera"])
  }

  @Test("should fall back to photos when the conversation stops taking videos")
  func fallsBackToPhotos() async {
    let fixture = CameraFixture()
    let model = await fixture.inVideoMode()
    #expect(model.mode == .video)

    model.onVideoEnabledChange(false)

    #expect(model.mode == .photo)
    #expect(fixture.camera.binds.last?.mode == .photo)
  }

  // MARK: Photos

  @Test("should hand a photo on in memory with its turn, one at a time")
  func handsPhotoOn() {
    let fixture = CameraFixture()
    let model = fixture.model
    model.onAppear()

    model.onShutterClick()
    model.onShutterClick()
    #expect(model.isCapturing)
    #expect(fixture.camera.photoRequests == 1)

    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
    fixture.camera.completePhoto(.captured(CapturedFrame(jpeg: jpeg, rotationDegrees: 90)))

    #expect(!model.isCapturing)
    #expect(fixture.actions.captured.map(\.jpeg) == [jpeg])
    #expect(fixture.actions.captured.map(\.rotationDegrees) == [90])
  }

  @Test("should say a capture failed, logging its code only, and clear it on the next shot")
  func captureFailure() {
    let fixture = CameraFixture()
    let model = fixture.model
    model.onAppear()

    model.onShutterClick()
    fixture.camera.completePhoto(.failed(codeName: "AVError(-11800)"))
    #expect(model.captureFailed)
    #expect(fixture.logs.messages(at: .warning) == ["Capture failed: AVError(-11800)"])

    model.onShutterClick()
    #expect(!model.captureFailed)
    fixture.camera.completePhoto(.notJpeg)

    #expect(model.captureFailed)
    #expect(fixture.actions.captured.isEmpty)
  }

  @Test("should keep the mode while a photo is taken, and clear a failure on a switch")
  func modeSwitchWaitsForPhoto() {
    let fixture = CameraFixture()
    let model = fixture.model
    model.onAppear()
    model.onShutterClick()

    model.onModeChange(.video)
    #expect(model.mode == .photo)

    fixture.camera.completePhoto(.notJpeg)
    model.onModeChange(.video)

    #expect(model.mode == .video)
    #expect(!model.captureFailed)
  }

  @Test("should drop a photo that arrives after the screen went")
  func dropsLatePhoto() {
    let fixture = CameraFixture()
    let model = fixture.model
    model.onAppear()
    model.onShutterClick()

    model.onDisappear()
    fixture.camera.completePhoto(
      .captured(CapturedFrame(jpeg: Data([0xFF, 0xD8]), rotationDegrees: 0)))

    #expect(fixture.actions.captured.isEmpty)
  }

  // MARK: The microphone

  @Test("should ask for the microphone when the video mode first opens, and only then")
  func asksMicrophoneOnce() async {
    let microphone = FakeMicrophonePermission(isGranted: false, answer: false)
    let fixture = CameraFixture(microphone: microphone)
    let model = await fixture.inVideoMode()
    #expect(microphone.requests == 1)
    #expect(model.recordsWithoutSound)

    model.onModeChange(.photo)
    #expect(!model.recordsWithoutSound)
    model.onModeChange(.video)
    await model.microphoneRequest?.value

    #expect(microphone.requests == 1)
  }

  @Test("should ask for no microphone that is granted, nor in the photo mode")
  func asksNoGrantedMicrophone() async {
    let granted = FakeMicrophonePermission(isGranted: true)
    _ = await CameraFixture(microphone: granted).inVideoMode()
    #expect(granted.requests == 0)

    let refused = FakeMicrophonePermission(isGranted: false)
    CameraFixture(microphone: refused).model.onAppear()
    #expect(refused.requests == 0)
  }

  @Test(
    "should open Settings to allow the microphone once it was refused, and ask while it was not")
  func allowMicrophone() async {
    let microphone = FakeMicrophonePermission(isGranted: false, answer: false)
    let fixture = CameraFixture(microphone: microphone)
    let model = await fixture.inVideoMode()

    model.onAllowMicrophoneClick()
    #expect(microphone.settingsOpened == 1)
    #expect(microphone.requests == 1)

    let unasked = CameraFixture(microphone: FakeMicrophonePermission(isGranted: false))
    unasked.model.onAllowMicrophoneClick()
    await unasked.model.microphoneRequest?.value
    #expect(unasked.microphone.requests == 1)
  }

  // MARK: Recording

  @Test("should record into the file made for it, with sound as granted, and keep it")
  func recordsAndKeeps() async {
    let fixture = CameraFixture()
    let model = await fixture.recording()
    let recording = fixture.camera.recordings.first
    #expect(recording?.filePath == CameraFixture.filePath)
    #expect(recording?.withAudio == true)
    #expect(recording?.limitMs == 899_000)
    #expect(model.controller.state == .recording(elapsedMs: 0))
    #expect(!model.canFlip)

    fixture.camera.emit(.status(recordedMs: 1_500))
    #expect(model.controller.state == .recording(elapsedMs: 1_500))
    model.onRecordClick()
    #expect(fixture.camera.stops == 1)
    fixture.camera.emit(.finalized(usable: true, codeName: nil))

    #expect(fixture.actions.recorded == [CameraFixture.sourceUri])
    #expect(fixture.actions.discarded.isEmpty)
    #expect(model.controller.state == .idle)
    #expect(fixture.logs.entries.isEmpty)
  }

  @Test("should record without sound, and say so, while the microphone is not granted")
  func recordsWithoutSound() async {
    let microphone = FakeMicrophonePermission(isGranted: false, answer: false)
    let fixture = CameraFixture(microphone: microphone)
    let model = await fixture.recording()
    #expect(fixture.camera.recordings.first?.withAudio == false)

    microphone.isGranted = true
    model.onSceneActive()
    #expect(model.recordsWithoutSound)

    fixture.camera.emit(.finalized(usable: true, codeName: nil))
    #expect(!model.recordsWithoutSound)
  }

  @Test("should stop on its own at the limit")
  func stopsAtLimit() async {
    let fixture = CameraFixture()
    let model = await fixture.recording()

    fixture.camera.emit(.status(recordedMs: 899_000))

    #expect(fixture.camera.stops == 1)
    #expect(model.controller.state == .stopping(elapsedMs: 899_000))
  }

  @Test("should delete the file of a recording that failed and say so, logging its code only")
  func failedRecording() async {
    let fixture = CameraFixture()
    let model = await fixture.recording()

    fixture.camera.emit(.finalized(usable: false, codeName: "AVError(-11807)"))

    #expect(fixture.actions.discarded == [CameraFixture.sourceUri])
    #expect(fixture.actions.recorded.isEmpty)
    #expect(model.controller.failed)
    #expect(fixture.logs.messages(at: .warning) == ["Recording failed: AVError(-11807)"])
  }

  @Test("should delete the file of a recording the recorder refused to start, and say so")
  func refusedStart() async {
    let fixture = CameraFixture()
    fixture.camera.startError = FakeCaptureCamera.StartRefused()
    let model = await fixture.inVideoMode()

    model.onRecordClick()
    await model.recordingStart?.value

    #expect(fixture.actions.discarded == [CameraFixture.sourceUri])
    #expect(model.controller.failed)
    #expect(model.controller.state == .idle)
    #expect(fixture.logs.messages(at: .warning) == ["Recording not started: StartRefused"])
  }

  @Test("should fail when no file could be made, starting nothing")
  func noFile() async {
    let fixture = CameraFixture()
    fixture.actions.target = nil
    let model = await fixture.inVideoMode()

    model.onRecordClick()
    await model.recordingStart?.value
    #expect(model.controller.failed)

    fixture.actions.targetError = CancellationError()
    model.onRecordClick()
    await model.recordingStart?.value

    #expect(model.controller.failed)
    #expect(fixture.actions.targetRequests == 2)
    #expect(fixture.camera.recordings.isEmpty)
  }

  @Test(
    "should stop a recording when the screen goes, delete its file once finished, and let the camera go"
  )
  func leaveAbandons() async {
    let fixture = CameraFixture()
    let model = await fixture.recording()

    model.onDisappear()
    #expect(fixture.camera.stops == 1)
    #expect(fixture.camera.unbinds == 1)
    fixture.camera.emit(.finalized(usable: true, codeName: nil))

    #expect(fixture.actions.discarded == [CameraFixture.sourceUri])
    #expect(fixture.actions.recorded.isEmpty)
    #expect(!model.controller.failed)
  }

  @Test("should delete the file made for a screen that went meanwhile, starting nothing")
  func lateFileDeleted() async {
    let fixture = CameraFixture()
    fixture.actions.holdsTarget = true
    let model = await fixture.inVideoMode()

    model.onRecordClick()
    #expect(await waitUntil { fixture.actions.isHoldingTarget })
    model.onDisappear()
    fixture.actions.releaseTarget()
    await model.recordingStart?.value

    #expect(fixture.actions.discarded == [CameraFixture.sourceUri])
    #expect(fixture.camera.recordings.isEmpty)
    #expect(model.controller.state == .idle)
  }

  // MARK: The lock

  @Test("should let the camera go and close when the app locks, once")
  func lockCloses() async {
    let fixture = CameraFixture()
    let model = await fixture.recording()

    model.onAppLocked()
    model.onAppLocked()

    #expect(fixture.camera.stops == 1)
    #expect(fixture.camera.unbinds == 1)
    #expect(fixture.actions.closes == 1)
    fixture.camera.emit(.finalized(usable: true, codeName: nil))
    #expect(fixture.actions.discarded == [CameraFixture.sourceUri])
  }

  @Test("should bind nothing once the screen went, even when the camera is allowed after")
  func nothingAfterLeave() async {
    let fixture = CameraFixture(camera: FakeCaptureCamera(isAuthorized: false, accessAnswer: true))
    let model = fixture.model

    model.onAppear()
    model.onDisappear()
    await model.cameraRequest?.value

    #expect(fixture.camera.binds.isEmpty)
    #expect(!model.hasPermission)
  }

  // MARK: The return

  @Test(
    "should bind the camera again when the screen appears again after it went, as Android composes it afresh"
  )
  func reappearsBound() {
    let fixture = CameraFixture()
    let first = PhotoCaptureScreen.appear(fixture.model, isAppLocked: false, videoEnabled: true)
    #expect(first === fixture.model)
    first.onShutterClick()
    // A screen pushed over the chat beneath, with a photo in flight
    first.onDisappear()

    let shown = PhotoCaptureScreen.appear(first, isAppLocked: false, videoEnabled: true)
    #expect(shown !== first)
    #expect(!shown.isCapturing)
    fixture.camera.completePhoto(
      .captured(CapturedFrame(jpeg: Data([0xFF, 0xD8]), rotationDegrees: 0)))
    shown.onShutterClick()
    fixture.camera.completePhoto(
      .captured(CapturedFrame(jpeg: Data([0xFF, 0xD8]), rotationDegrees: 90)))

    #expect(fixture.camera.binds.map(\.mode) == [.photo, .photo])
    #expect(fixture.camera.unbinds == 1)
    #expect(fixture.camera.accessRequests == 0)
    #expect(fixture.actions.captured.map(\.rotationDegrees) == [90])
    #expect(fixture.actions.closes == 0)
    // Shown again without a leave, it stays as it is
    #expect(PhotoCaptureScreen.appear(shown, isAppLocked: false, videoEnabled: true) === shown)
    #expect(fixture.camera.binds.count == 2)
  }

  @Test(
    "should keep the lens, the mode and the microphone's answer across the return, and take the videos as they are"
  )
  func reappearKeeps() async {
    let microphone = FakeMicrophonePermission(isGranted: false, answer: false)
    let fixture = CameraFixture(microphone: microphone)
    let model = await fixture.inVideoMode()
    model.onFlipClick()
    model.onDisappear()

    let shown = PhotoCaptureScreen.appear(model, isAppLocked: false, videoEnabled: true)

    #expect(shown.lens == .front)
    #expect(shown.mode == .video)
    #expect(fixture.camera.binds.map(\.lens) == [.back, .back, .front, .front])
    #expect(fixture.camera.binds.map(\.mode) == [.photo, .video, .video, .video])
    #expect(shown.recordsWithoutSound)
    #expect(microphone.requests == 1)
    shown.onAllowMicrophoneClick()
    #expect(microphone.settingsOpened == 1)

    // The conversation stopped taking videos while the screen was away
    shown.onDisappear()
    let photos = PhotoCaptureScreen.appear(shown, isAppLocked: false, videoEnabled: false)

    #expect(photos.mode == .photo)
    #expect(fixture.camera.binds.last?.mode == .photo)
  }

  @Test("should still delete the recording under way as the screen went, once it is back")
  func reappearDiscardsRecording() async {
    let fixture = CameraFixture()
    let model = await fixture.recording()
    model.onDisappear()

    let shown = PhotoCaptureScreen.appear(model, isAppLocked: false, videoEnabled: true)
    fixture.camera.emit(.finalized(usable: true, codeName: nil))

    #expect(shown.controller !== model.controller)
    #expect(shown.controller.state == .idle)
    #expect(!shown.controller.failed)
    #expect(fixture.actions.discarded == [CameraFixture.sourceUri])
    #expect(fixture.actions.recorded.isEmpty)
    shown.onRecordClick()
    await shown.recordingStart?.value
    #expect(fixture.camera.recordings.count == 2)
  }

  @Test("should not come back once the lock took the screen down")
  func lockedStaysDown() {
    let fixture = CameraFixture()
    let model = PhotoCaptureScreen.appear(fixture.model, isAppLocked: false, videoEnabled: true)
    model.onAppLocked()

    let shown = PhotoCaptureScreen.appear(model, isAppLocked: false, videoEnabled: true)

    #expect(shown === model)
    #expect(fixture.camera.binds.count == 1)
    #expect(fixture.actions.closes == 1)
  }

  @Test("should close the screen when it appears while the app is locked, first or again")
  func appearLockedCloses() {
    let fresh = CameraFixture()
    _ = PhotoCaptureScreen.appear(fresh.model, isAppLocked: true, videoEnabled: true)
    #expect(fresh.camera.binds.isEmpty)
    #expect(fresh.actions.closes == 1)

    let back = CameraFixture()
    let model = PhotoCaptureScreen.appear(back.model, isAppLocked: false, videoEnabled: true)
    model.onDisappear()
    let shown = PhotoCaptureScreen.appear(model, isAppLocked: true, videoEnabled: true)

    #expect(back.camera.binds.count == 1)
    #expect(back.actions.closes == 1)
    #expect(PhotoCaptureScreen.appear(shown, isAppLocked: false, videoEnabled: true) === shown)
    #expect(back.camera.binds.count == 1)
  }

  @Test("should close from the close control")
  func closes() {
    let fixture = CameraFixture()

    fixture.model.onCloseClick()

    #expect(fixture.actions.closes == 1)
  }
}
