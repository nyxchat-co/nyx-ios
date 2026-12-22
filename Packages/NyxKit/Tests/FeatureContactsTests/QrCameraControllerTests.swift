@preconcurrency import AVFoundation
import NyxTestSupport
import Testing
import UIKit

@testable import FeatureContacts

/// What a closure the controller is handed was called with, in order.
@MainActor
final class CallLog<Value> {
  private(set) var values: [Value] = []

  func record(_ value: Value) {
    values.append(value)
  }
}

/// When the Scan code tab's camera runs, and where its codes go: the lifecycle nyx-android's
/// `CameraPreview` binds its camera to, with the stops the port adds for the lock and the app's
/// modals.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QrCameraControllerTests {
  @Test(
    "the session starts again after a reset of the media services and no other error",
    arguments: [
      (AVError.Code.mediaServicesWereReset, true), (.deviceIsNotAvailableInBackground, false),
      (.unknown, false),
    ])
  func restartsAfter(code: AVError.Code, restarts: Bool) {
    let notification = Notification(
      name: AVCaptureSession.runtimeErrorNotification,
      userInfo: [AVCaptureSessionErrorKey: AVError(code)])
    #expect(CaptureSession.restarts(after: notification) == restarts)
  }

  @Test(
    "zooms in only as far as the closest focus needs, never past two times",
    arguments: [
      (distance: -1, fieldOfView: Float(63), start: 1.0, zoom: 1.0),
      (distance: 50, fieldOfView: Float(63), start: 1.0, zoom: 1.0),
      (distance: 120, fieldOfView: Float(63), start: 1.0, zoom: 1.47),
      (distance: 1_000, fieldOfView: Float(63), start: 1.0, zoom: 2.0),
      // A virtual device started on its wide lens at 2x, with that lens's distance: the same 1.47
      // as a lone wide
      (distance: 120, fieldOfView: Float(101.576), start: 2.0, zoom: 1.47),
      // Started at 1 on an ultra-wide that focuses close, with its own distance: no zoom
      (distance: 20, fieldOfView: Float(101.576), start: 1.0, zoom: 1.0),
    ])
  func closeFocusZoom(distance: Int, fieldOfView: Float, start: CGFloat, zoom: Double) {
    let factor = CaptureSession.closeFocusZoom(
      minimumFocusDistance: distance, fieldOfView: fieldOfView, start: start)

    #expect(abs(factor - zoom) < 0.01)
  }

  @Test(
    "the system is asked as the tab opens, and Allow Camera shows only when it leaves the camera refused",
    arguments: [
      (isAuthorized: true, answer: true, asks: 0, showsButton: false),
      (isAuthorized: false, answer: true, asks: 1, showsButton: false),
      (isAuthorized: false, answer: false, asks: 1, showsButton: true),
    ])
  func asksOnOpen(isAuthorized: Bool, answer: Bool, asks: Int, showsButton: Bool) async {
    let camera = FakeQrCodeCamera(isAuthorized: isAuthorized, accessAnswer: answer)
    let controller = QrCameraController(camera: camera)
    let changes = CallLog<Bool>()
    #expect(!controller.showsAllowButton)

    await controller.askOnOpen { changes.record($0) }

    #expect(camera.requestCount == asks)
    #expect(changes.values == (asks == 0 ? [] : [answer]))
    #expect(controller.showsAllowButton == showsButton)
  }

  @Test("a camera refused on a scan screen offers Allow Camera until Settings allows it")
  func allowedInSettings() async {
    let camera = FakeQrCodeCamera(isAuthorized: false, accessAnswer: false)
    let controller = QrCameraController(camera: camera)
    await withCheckedContinuation { answered in
      controller.appeared(onCode: { _ in }, onPermissionStateChanged: { _ in answered.resume() })
    }
    #expect(controller.showsAllowButton)

    controller.update(isSceneActive: false, isAppLocked: false, isAnyModalVisible: false)
    camera.isAuthorized = true
    controller.update(isSceneActive: true, isAppLocked: false, isAnyModalVisible: false)

    #expect(!controller.showsAllowButton)
    #expect(controller.isRunning)
  }

  @Test("the camera runs only on screen, allowed, active, unlocked and with no modal up")
  func shouldRun() {
    #expect(
      QrCameraController.shouldRun(
        isOnScreen: true, isAuthorized: true, isSceneActive: true, isAppLocked: false,
        isAnyModalVisible: false))
    #expect(
      !QrCameraController.shouldRun(
        isOnScreen: false, isAuthorized: true, isSceneActive: true, isAppLocked: false,
        isAnyModalVisible: false))
    #expect(
      !QrCameraController.shouldRun(
        isOnScreen: true, isAuthorized: false, isSceneActive: true, isAppLocked: false,
        isAnyModalVisible: false))
    #expect(
      !QrCameraController.shouldRun(
        isOnScreen: true, isAuthorized: true, isSceneActive: false, isAppLocked: false,
        isAnyModalVisible: false))
    #expect(
      !QrCameraController.shouldRun(
        isOnScreen: true, isAuthorized: true, isSceneActive: true, isAppLocked: true,
        isAnyModalVisible: false))
    #expect(
      !QrCameraController.shouldRun(
        isOnScreen: true, isAuthorized: true, isSceneActive: true, isAppLocked: false,
        isAnyModalVisible: true))
  }

  @Test("an allowed camera starts as the preview appears, without asking, and stops as it leaves")
  func startsAndStops() {
    let camera = FakeQrCodeCamera(isAuthorized: true)
    let controller = QrCameraController(camera: camera)

    controller.appeared(onCode: { _ in }, onPermissionStateChanged: { _ in })

    #expect(controller.isRunning)
    #expect(camera.startCount == 1)
    #expect(camera.requestCount == 0)

    controller.disappeared()

    #expect(!controller.isRunning)
    #expect(camera.stopCount == 1)
  }

  @Test("a camera not yet allowed is asked for, and starts once the user allows it")
  func asksThenStarts() async {
    let camera = FakeQrCodeCamera(isAuthorized: false, accessAnswer: true)
    let controller = QrCameraController(camera: camera)
    let answers = CallLog<Bool>()

    controller.appeared(onCode: { _ in }, onPermissionStateChanged: answers.record)
    #expect(!controller.isRunning)

    #expect(await waitUntil { answers.values == [true] })
    #expect(camera.requestCount == 1)
    #expect(controller.isAuthorized)
    #expect(controller.isRunning)
    #expect(camera.startCount == 1)
  }

  @Test("a refusal is reported and the camera stays off")
  func refusalKeepsCameraOff() async {
    let camera = FakeQrCodeCamera(isAuthorized: false, accessAnswer: false)
    let controller = QrCameraController(camera: camera)
    let answers = CallLog<Bool>()

    controller.appeared(onCode: { _ in }, onPermissionStateChanged: answers.record)

    #expect(await waitUntil { answers.values == [false] })
    #expect(!controller.isAuthorized)
    #expect(!controller.isRunning)
    #expect(camera.startCount == 0)
  }

  @Test("the background, the lock and a modal each stop the camera, and their end starts it")
  func conditionsStopAndRestart() {
    let camera = FakeQrCodeCamera()
    let controller = QrCameraController(camera: camera)
    controller.appeared(onCode: { _ in }, onPermissionStateChanged: { _ in })

    controller.update(isSceneActive: false, isAppLocked: false, isAnyModalVisible: false)
    #expect(!controller.isRunning)
    controller.update(isSceneActive: true, isAppLocked: false, isAnyModalVisible: false)
    #expect(controller.isRunning)

    controller.update(isSceneActive: true, isAppLocked: true, isAnyModalVisible: false)
    #expect(!controller.isRunning)
    controller.update(isSceneActive: true, isAppLocked: false, isAnyModalVisible: false)

    controller.update(isSceneActive: true, isAppLocked: false, isAnyModalVisible: true)
    #expect(!controller.isRunning)
    controller.update(isSceneActive: true, isAppLocked: false, isAnyModalVisible: false)
    #expect(controller.isRunning)

    #expect(camera.startCount == 4)
    #expect(camera.stopCount == 3)
  }

  @Test("an update that changes nothing neither starts nor stops the camera again")
  func unchangedConditions() {
    let camera = FakeQrCodeCamera()
    let controller = QrCameraController(camera: camera)
    controller.appeared(onCode: { _ in }, onPermissionStateChanged: { _ in })

    controller.update(isSceneActive: true, isAppLocked: false, isAnyModalVisible: false)

    #expect(camera.startCount == 1)
    #expect(camera.stopCount == 0)
  }

  @Test("a modal up before the preview appears keeps the camera off")
  func modalBeforeAppearing() {
    let camera = FakeQrCodeCamera()
    let controller = QrCameraController(camera: camera)

    controller.update(isSceneActive: true, isAppLocked: false, isAnyModalVisible: true)
    controller.appeared(onCode: { _ in }, onPermissionStateChanged: { _ in })

    #expect(!controller.isRunning)
    #expect(camera.startCount == 0)
  }

  @Test("codes reach onCode only while the camera runs, and never a blank one")
  func deliversCodesWhileRunning() {
    let camera = FakeQrCodeCamera()
    let controller = QrCameraController(camera: camera)
    let codes = CallLog<String>()
    controller.appeared(onCode: codes.record, onPermissionStateChanged: { _ in })
    let onCode = camera.onCode

    onCode?("payload")
    onCode?(" \t")
    onCode?("")
    #expect(codes.values == ["payload"])

    controller.update(isSceneActive: true, isAppLocked: true, isAnyModalVisible: false)
    onCode?("while locked")
    #expect(codes.values == ["payload"])

    controller.disappeared()
    onCode?("after leaving")
    #expect(codes.values == ["payload"])
  }
}
