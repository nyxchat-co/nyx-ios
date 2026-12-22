import Foundation
import UIKit

/// Which camera the in-app camera shows: CameraX's `LENS_FACING_BACK` and `LENS_FACING_FRONT`.
public enum CameraLens: Sendable, Hashable {
  case back
  case front

  /// The other camera, for the flip.
  var flipped: CameraLens { self == .back ? .front : .back }
}

/// A photo the camera took, in memory (`docs/protocols/attachments.md`, "On the device"): the JPEG
/// bytes as the sensor wrote them and the clockwise turn that makes them upright, as CameraX's
/// in-memory `ImageProxy` and its `rotationDegrees` hand them over. Its description leaves the
/// bytes out of any log.
public struct CapturedFrame: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  public var jpeg: Data
  public var rotationDegrees: Int

  public init(jpeg: Data, rotationDegrees: Int) {
    self.jpeg = jpeg
    self.rotationDegrees = rotationDegrees
  }

  public var description: String { "CapturedFrame(rotationDegrees=\(rotationDegrees))" }
  public var debugDescription: String { description }
}

/// How a photo capture ended: CameraX's `onCaptureSuccess` with a JPEG frame or with one that is
/// not, and its `onError`.
public enum PhotoCaptureResult: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// The frame, in memory.
  case captured(CapturedFrame)
  /// A frame came, but not as a JPEG.
  case notJpeg
  /// The capture failed; `codeName` names the failure and nothing else, so it may be logged.
  case failed(codeName: String)

  public var description: String {
    switch self {
    case .captured(let frame): "captured(\(frame))"
    case .notJpeg: "notJpeg"
    case .failed(let codeName): "failed(\(codeName))"
    }
  }

  public var debugDescription: String { description }
}

/// How binding the camera to the screen ended: CameraX's `bindToLifecycle` in the provider's
/// listener.
public enum CameraBinding: Sendable, Hashable {
  /// The camera runs; `canFlip` says whether the device has both a back and a front camera.
  case bound(canFlip: Bool)
  /// It could not be bound; `typeName` names the failure's type and nothing else.
  case failed(typeName: String)
}

/// What a recording tells the screen as it goes: CameraX's `VideoRecordEvent`, as far as the
/// screen listens.
public enum RecorderEvent: Sendable, Hashable {
  /// The recorder started writing: `VideoRecordEvent.Start`.
  case started
  /// The recorder has `recordedMs` of video: `VideoRecordEvent.Status`.
  case status(recordedMs: Int64)
  /// The recorder finished the file: `VideoRecordEvent.Finalize`. `usable` when what it wrote is
  /// a whole recording (a stop, the length limit, the camera going away in the background);
  /// `codeName` names a failure and nothing else, so it may be logged.
  case finalized(usable: Bool, codeName: String?)
}

/// The camera hardware the in-app camera drives (`docs/protocols/attachments.md`, "On the device"):
/// the CameraX `ProcessCameraProvider` with its `Preview`, `ImageCapture` and `VideoCapture` use
/// cases that nyx-android's `PhotoCaptureScreen` binds, behind a protocol so that the screen's
/// model is tested with a fake. `AVCaptureCamera` is the one over AVFoundation.
///
/// Every call runs on the main actor and every completion arrives there.
@MainActor
public protocol CaptureCamera: AnyObject {
  /// Whether the user has allowed the camera.
  var isAuthorized: Bool { get }

  /// Asks the user for the camera when they have not decided yet, and answers whether it is
  /// allowed. Once the user has decided the system asks no more, and the answer comes at once.
  func requestAccess() async -> Bool

  /// Binds `lens` with the use case of `mode` only, the photo output or the movie output, in place
  /// of what was bound before, and runs it: a photo and a video use case together are not bound,
  /// as on Android. `completion` gets the outcome once.
  func bind(
    lens: CameraLens, mode: CameraMode, completion: @escaping @MainActor (CameraBinding) -> Void)

  /// Stops the camera and lets it go: the screen left.
  func unbind()

  /// Takes a photo in memory, never into a file or the photo library. `completion` gets the
  /// outcome once.
  func takePhoto(completion: @escaping @MainActor (PhotoCaptureResult) -> Void)

  /// Starts recording into the file at `filePath`, which must not exist yet, with sound only when
  /// `withAudio`, stopping on its own at `limitMs`. The recording's events go to `onEvent`, the
  /// last of them `RecorderEvent.finalized`.
  ///
  /// - Throws: when the recording cannot start, before any event.
  func startRecording(
    toFilePath filePath: String, withAudio: Bool, limitMs: Int64,
    onEvent: @escaping @MainActor (RecorderEvent) -> Void
  ) throws

  /// Asks the recording under way to stop; it finishes the file and ends with
  /// `RecorderEvent.finalized`.
  func stopRecording()

  /// A view that shows what the camera sees, filling its bounds.
  func makePreviewView() -> UIView
}
