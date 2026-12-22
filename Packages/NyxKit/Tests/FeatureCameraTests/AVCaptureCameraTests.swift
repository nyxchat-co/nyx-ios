@preconcurrency import AVFoundation
import Foundation
import NyxTestSupport
import Testing
import UIKit
import os

@testable import FeatureCamera

/// The AVFoundation side of the in-app camera (`docs/protocols/attachments.md`, "On the device") as
/// far as it runs without a camera: the turn a photo's EXIF orientation names, which finished
/// recordings count as whole, the failure codes it logs, which name no file, the frame's
/// description, which leaves the bytes out, the adapter itself on the Simulator, which has no
/// camera: making it sets up nothing, a photo or a recording asked before a bind fails, and a
/// bind's outcome arrives once, the last bind's only; and the session's microphone, over a stand-in
/// input: never in for a recording the movie output cannot take, and out once a recording ends.
/// What needs the hardware (the JPEG settings, mirroring, rotation, the movie output's limit and
/// the device's microphone, the interruption in the background) is on the device-check list in
/// `docs/parity.md`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AVCaptureCameraTests {
  @Test(
    "should start the session again after a reset of the media services and no other error",
    arguments: [
      (AVError.Code.mediaServicesWereReset, true), (.deviceIsNotAvailableInBackground, false),
      (.unknown, false),
    ])
  func restartsAfter(code: AVError.Code, restarts: Bool) {
    let notification = Notification(
      name: AVCaptureSession.runtimeErrorNotification,
      userInfo: [AVCaptureSessionErrorKey: AVError(code)])
    #expect(CameraSession.restarts(after: notification) == restarts)
  }

  @Test("should turn a photo upright by its EXIF orientation, an unknown one counting as upright")
  func rotationFromExif() {
    #expect(rotationDegrees(exifOrientation: 1) == 0)
    #expect(rotationDegrees(exifOrientation: 6) == 90)
    #expect(rotationDegrees(exifOrientation: 3) == 180)
    #expect(rotationDegrees(exifOrientation: 8) == 270)
    #expect(rotationDegrees(exifOrientation: 2) == 0)
    #expect(rotationDegrees(exifOrientation: nil) == 0)
  }

  @Test("should count a recording as whole with no error, or one AVFoundation says finished")
  func usableRecordings() {
    #expect(isUsableRecording(nil))
    #expect(
      isUsableRecording(
        NSError(
          domain: AVFoundationErrorDomain, code: AVError.maximumDurationReached.rawValue,
          userInfo: [AVErrorRecordingSuccessfullyFinishedKey: true])))
    #expect(
      !isUsableRecording(
        NSError(
          domain: AVFoundationErrorDomain, code: AVError.diskFull.rawValue,
          userInfo: [AVErrorRecordingSuccessfullyFinishedKey: false])))
    // A full disk stops the recording with a finished file, but Android counts it unusable
    #expect(
      !isUsableRecording(
        NSError(
          domain: AVFoundationErrorDomain, code: AVError.diskFull.rawValue,
          userInfo: [AVErrorRecordingSuccessfullyFinishedKey: true])))
    #expect(
      !isUsableRecording(
        NSError(domain: AVFoundationErrorDomain, code: AVError.unknown.rawValue)))
  }

  @Test("should log a capture failure by its code, never its file")
  func codeNameHidesFile() {
    let error = NSError(
      domain: AVFoundationErrorDomain, code: -11_800,
      userInfo: [NSFilePathErrorKey: "/private/var/tmp/secret.mov"])

    #expect(captureCodeName(error) == "AVError(-11800)")
  }

  @Test("should describe a frame without its bytes")
  func frameDescription() {
    let frame = CapturedFrame(jpeg: Data([0xFF, 0xD8, 0x01, 0x02]), rotationDegrees: 90)

    #expect("\(frame)" == "CapturedFrame(rotationDegrees=90)")
    #expect(String(reflecting: frame) == "CapturedFrame(rotationDegrees=90)")
    #expect(
      "\(PhotoCaptureResult.captured(frame))" == "captured(CapturedFrame(rotationDegrees=90))")
  }

  @Test("should show the camera filling its view over black")
  func previewView() {
    let camera = AVCaptureCamera()

    let view = camera.makePreviewView()

    let layer = view.layer as? AVCaptureVideoPreviewLayer
    #expect(layer != nil)
    #expect(layer?.session != nil)
    #expect(layer?.videoGravity == .resizeAspectFill)
  }

  @Test("should fail a photo asked before the camera was bound")
  func photoBeforeBind() async {
    let camera = AVCaptureCamera()
    var results: [String] = []

    camera.takePhoto { results.append("\($0)") }

    #expect(await waitUntil { !results.isEmpty })
    #expect(results == ["failed(NotBound)"])
  }

  @Test("should refuse a recording asked before the movie output was bound")
  func recordingBeforeBind() {
    let camera = AVCaptureCamera()

    #expect(throws: CameraNotReadyError.self) {
      try camera.startRecording(
        toFilePath: NSTemporaryDirectory() + "never.mov", withAudio: false, limitMs: 1_000,
        onEvent: { _ in })
    }
  }

  @Test("should leave the microphone out for a recording the movie output cannot take")
  func noMicrophoneForRefusedRecording() async {
    let asks = OSAllocatedUnfairLock(initialState: 0)
    let capture = CameraSession(microphone: {
      asks.withLock { $0 += 1 }
      return standInMicrophone()
    })
    let ends = OSAllocatedUnfairLock<[String]>(initialState: [])
    let delegate = RecordingDelegate(
      capture: capture, onStarted: {},
      onFinished: { usable, codeName in
        ends.withLock { $0.append("usable=\(usable) \(codeName ?? "-")") }
      })

    capture.startRecording(
      to: URL(fileURLWithPath: NSTemporaryDirectory() + "never.mov"), withAudio: true,
      limitMs: 1_000, angle: nil, delegate: delegate)

    let inputs = await capture.onQueue { capture.session.inputs.count }
    #expect(ends.withLock { $0 } == ["usable=false NotBound"])
    #expect(asks.withLock { $0 } == 0)
    #expect(inputs == 0)
  }

  @Test(
    "should take the microphone out of the session once a recording ends, whole or not",
    arguments: [true, false])
  func microphoneOutOnceRecordingEnds(usable: Bool) async {
    let capture = CameraSession(microphone: { standInMicrophone() })
    let ends = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let delegate = RecordingDelegate(
      capture: capture, onStarted: {},
      onFinished: { usable, _ in ends.withLock { $0.append(usable) } })
    await capture.onQueue { capture.setAudio(true) }
    #expect(await capture.onQueue { capture.session.inputs.count } == 1)

    delegate.fileOutput(
      AVCaptureMovieFileOutput(),
      didFinishRecordingTo: URL(fileURLWithPath: NSTemporaryDirectory() + "ended.mov"), from: [],
      error: usable
        ? nil : NSError(domain: AVFoundationErrorDomain, code: AVError.diskFull.rawValue))

    let inputs = await capture.onQueue { capture.session.inputs.count }
    #expect(ends.withLock { $0 } == [usable])
    #expect(inputs == 0)
  }

  #if targetEnvironment(simulator)
    @Test("should say no camera could be bound where there is none, for the last bind only")
    func bindWithoutCamera() async {
      let camera = AVCaptureCamera()
      var outcomes: [CameraBinding] = []

      camera.bind(lens: .back, mode: .photo) { outcomes.append($0) }
      camera.bind(lens: .front, mode: .video) { outcomes.append($0) }

      #expect(await waitUntil { !outcomes.isEmpty })
      #expect(outcomes == [.failed(typeName: "NoCamera")])
      camera.unbind()
    }
  #endif
}

/// An input any session takes and no device backs, in place of the microphone, which a test must
/// not open: a timed-metadata input of titles.
private func standInMicrophone() -> AVCaptureInput? {
  var description: CMFormatDescription?
  let specifications: [[String: Any]] = [
    [
      kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:
        AVMetadataIdentifier.quickTimeMetadataTitle.rawValue,
      kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
        kCMMetadataBaseDataType_UTF8 as String,
    ]
  ]
  CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
    allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
    metadataSpecifications: specifications as CFArray, formatDescriptionOut: &description)
  guard let description else { return nil }
  return AVCaptureMetadataInput(formatDescription: description, clock: CMClockGetHostTimeClock())
}
