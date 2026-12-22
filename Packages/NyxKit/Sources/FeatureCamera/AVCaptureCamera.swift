@preconcurrency import AVFoundation
import ImageIO
import NyxDesignSystem
import NyxDomain
import UIKit
import os

/// The device's cameras as a `CaptureCamera` (`docs/protocols/attachments.md`, "On the device"): an
/// `AVCaptureSession` with one camera input and, by mode, an `AVCapturePhotoOutput` or an
/// `AVCaptureMovieFileOutput`, in place of CameraX's `ImageCapture` and `VideoCapture` use cases.
///
/// - **Photos** never touch the disk: each is asked as a JPEG and handed over in memory, its
///   `fileDataRepresentation()`, with the clockwise turn its EXIF orientation names, as CameraX
///   hands over an in-memory `ImageProxy` with its `rotationDegrees`. The photo output never
///   mirrors the front camera, as CameraX's `ImageCapture` does not, so the orientation is always
///   one of the four plain turns. The attachment layer decodes the frame without its EXIF
///   orientation, turns it once and writes it again with no metadata (`CapturedPhotos`).
/// - **Videos** are recorded raw into the file the screen names, under the app's `tmp/`, at HD
///   (1280 × 720, the session's `.high` where HD is not offered, as Android's quality selector
///   falls back), with an audio input only while a recording with sound runs, and no metadata of
///   the output's own. The output stops on its own at the limit it is given
///   (`maxRecordedDuration`). Its recorded length is read every `progressInterval` while it
///   records, for the elapsed time: CameraX's `VideoRecordEvent.Status`.
/// - Each capture and recording takes the device's rotation for a level horizon
///   (`AVCaptureDevice.RotationCoordinator`), and the preview follows it.
///
/// There is no photo library, no `UIImagePickerController` and no other app's camera, which would
/// leave the original in the library and its iCloud backup.
///
/// The session is set up, started and stopped on a queue of its own, as AVFoundation asks; making
/// the camera sets up nothing, so a view can make one on every pass. Nothing it logs names a file
/// or a device.
@MainActor
public final class AVCaptureCamera: CaptureCamera {
  private lazy var capture = CameraSession()
  private let clock: any Clock<Duration>
  private let progressInterval: Duration

  /// The mode the session is bound to, once a bind succeeded; nil before and after `unbind()`.
  private var boundMode: CameraMode?
  /// Each bind's number: a bind's completion that arrives after a later bind or an unbind is
  /// dropped.
  private var bindGeneration = 0
  /// The photo captures in flight, which the photo output holds only weakly.
  private var photoDelegates: [Int: PhotoDelegate] = [:]
  private var nextPhoto = 0
  /// The recording in flight, which the movie output holds only while it records.
  private var recording: RecordingDelegate?
  private var progressJob: Task<Void, Never>?

  private weak var previewLayer: AVCaptureVideoPreviewLayer?
  private var rotation: AVCaptureDevice.RotationCoordinator?
  private var rotationObservation: NSKeyValueObservation?

  /// - Parameters:
  ///   - clock: what the recorded length is read on.
  ///   - progressInterval: how often the recorded length is read while a recording runs.
  public init(
    clock: any Clock<Duration> = ContinuousClock(), progressInterval: Duration = .milliseconds(100)
  ) {
    self.clock = clock
    self.progressInterval = progressInterval
  }

  public var isAuthorized: Bool {
    AVCaptureDevice.authorizationStatus(for: .video) == .authorized
  }

  public func requestAccess() async -> Bool {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: return true
    case .notDetermined:
      return await OwnSystemUIPresence.shared.during {
        await AVCaptureDevice.requestAccess(for: .video)
      }
    default: return false
    }
  }

  public func bind(
    lens: CameraLens, mode: CameraMode, completion: @escaping @MainActor (CameraBinding) -> Void
  ) {
    bindGeneration += 1
    let generation = bindGeneration
    boundMode = nil
    capture.bind(lens: lens, mode: mode) { [weak self] outcome in
      Task { @MainActor in
        guard let self, generation == self.bindGeneration else { return }
        switch outcome {
        case .bound(let device, let canFlip):
          self.boundMode = mode
          self.followRotation(of: device)
          completion(.bound(canFlip: canFlip))
        case .failed(let typeName):
          completion(.failed(typeName: typeName))
        }
      }
    }
  }

  public func unbind() {
    bindGeneration += 1
    boundMode = nil
    rotationObservation?.invalidate()
    rotationObservation = nil
    rotation = nil
    capture.unbind()
  }

  public func takePhoto(completion: @escaping @MainActor (PhotoCaptureResult) -> Void) {
    let id = nextPhoto
    nextPhoto += 1
    let delegate = PhotoDelegate { [weak self] result in
      Task { @MainActor in
        self?.photoDelegates[id] = nil
        completion(result)
      }
    }
    photoDelegates[id] = delegate
    guard boundMode == .photo else {
      delegate.finish(.failed(codeName: "NotBound"))
      return
    }
    capture.capturePhoto(
      angle: rotation?.videoRotationAngleForHorizonLevelCapture, delegate: delegate)
  }

  public func startRecording(
    toFilePath filePath: String, withAudio: Bool, limitMs: Int64,
    onEvent: @escaping @MainActor (RecorderEvent) -> Void
  ) throws {
    guard boundMode == .video, recording == nil else { throw CameraNotReadyError() }
    let delegate = RecordingDelegate(
      capture: capture,
      onStarted: { [weak self] in
        Task { @MainActor in
          onEvent(.started)
          self?.startProgress(onEvent: onEvent)
        }
      },
      onFinished: { [weak self] usable, codeName in
        Task { @MainActor in
          self?.stopProgress()
          self?.recording = nil
          onEvent(.finalized(usable: usable, codeName: codeName))
        }
      })
    recording = delegate
    capture.startRecording(
      to: URL(fileURLWithPath: filePath), withAudio: withAudio, limitMs: limitMs,
      angle: rotation?.videoRotationAngleForHorizonLevelCapture, delegate: delegate)
  }

  public func stopRecording() {
    capture.stopRecording()
  }

  public func makePreviewView() -> UIView {
    let view = PreviewView()
    view.previewLayer?.session = capture.session
    view.previewLayer?.videoGravity = .resizeAspectFill
    view.backgroundColor = .black
    previewLayer = view.previewLayer
    return view
  }

  /// Turns the preview with `device` for a level horizon from now on, and keeps the coordinator
  /// the captures read their turn from.
  private func followRotation(of device: AVCaptureDevice) {
    rotationObservation?.invalidate()
    let coordinator = AVCaptureDevice.RotationCoordinator(
      device: device, previewLayer: previewLayer)
    rotation = coordinator
    rotationObservation = coordinator.observe(
      \.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]
    ) { [weak self] coordinator, _ in
      let angle = coordinator.videoRotationAngleForHorizonLevelPreview
      Task { @MainActor in
        guard let connection = self?.previewLayer?.connection,
          connection.isVideoRotationAngleSupported(angle)
        else { return }
        connection.videoRotationAngle = angle
      }
    }
  }

  /// Reads the recorded length every `progressInterval` until the recording ends.
  private func startProgress(onEvent: @escaping @MainActor (RecorderEvent) -> Void) {
    stopProgress()
    let capture = capture
    let clock = clock
    let interval = progressInterval
    progressJob = Task {
      while !Task.isCancelled {
        do {
          try await clock.sleep(for: interval)
        } catch {
          return
        }
        let recordedMs = await capture.recordedMs()
        if Task.isCancelled { return }
        onEvent(.status(recordedMs: recordedMs))
      }
    }
  }

  private func stopProgress() {
    progressJob?.cancel()
    progressJob = nil
  }

  /// A view whose layer is the session's preview.
  private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    /// The view's layer, which is of `layerClass`.
    var previewLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
  }
}

/// A recording was asked before the movie output was bound, or while one runs.
struct CameraNotReadyError: Error {}

/// The clockwise turn, in degrees, that makes a frame of EXIF `orientation` upright: 1 is upright,
/// 6 a quarter turn, 3 a half and 8 three quarters. The photo output never mirrors, so the
/// mirrored orientations do not come; they, and a missing one, count as upright.
func rotationDegrees(exifOrientation orientation: UInt32?) -> Int {
  switch orientation {
  case 3: 180
  case 6: 90
  case 8: 270
  default: 0
  }
}

/// Whether a recording that finished with `error` left a whole file: none, or one AVFoundation
/// says finished successfully all the same (the length or file size limit, the session
/// interrupted in the background), as CameraX counts `ERROR_DURATION_LIMIT_REACHED`,
/// `ERROR_FILE_SIZE_LIMIT_REACHED` and `ERROR_SOURCE_INACTIVE`. A recording stopped by a full
/// disk is not usable, even when AVFoundation finished its file, as Android's
/// `ERROR_INSUFFICIENT_STORAGE` is not.
func isUsableRecording(_ error: (any Error)?) -> Bool {
  guard let error else { return true }
  let nsError = error as NSError
  if nsError.domain == AVFoundationErrorDomain, nsError.code == AVError.Code.diskFull.rawValue {
    return false
  }
  return nsError.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
}

/// A failure by its code alone: the error's text can name the file.
func captureCodeName(_ error: any Error) -> String {
  "AVError(\((error as NSError).code))"
}

/// One photo capture, which hands its outcome on once: the processed photo, or the capture's end
/// without one.
private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, Sendable {
  private let deliver: @Sendable (PhotoCaptureResult) -> Void
  private let delivered = OSAllocatedUnfairLock(initialState: false)

  init(deliver: @escaping @Sendable (PhotoCaptureResult) -> Void) {
    self.deliver = deliver
  }

  /// Hands `result` on, unless an outcome went already.
  func finish(_ result: PhotoCaptureResult) {
    let first = delivered.withLock { delivered in
      defer { delivered = true }
      return !delivered
    }
    if first { deliver(result) }
  }

  func photoOutput(
    _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
    error: (any Error)?
  ) {
    if let error {
      finish(.failed(codeName: captureCodeName(error)))
      return
    }
    guard let jpeg = photo.fileDataRepresentation(), jpeg.starts(with: [0xFF, 0xD8]) else {
      finish(.notJpeg)
      return
    }
    let orientation = photo.metadata[kCGImagePropertyOrientation as String] as? UInt32
    finish(
      .captured(
        CapturedFrame(jpeg: jpeg, rotationDegrees: rotationDegrees(exifOrientation: orientation))))
  }

  func photoOutput(
    _ output: AVCapturePhotoOutput,
    didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: (any Error)?
  ) {
    // A capture that ended before any photo was processed
    finish(.failed(codeName: error.map(captureCodeName) ?? "NoPhoto"))
  }
}

/// One recording's start and end, as the movie output reports them. Its end takes the microphone
/// out of `capture`'s session.
final class RecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, Sendable {
  private let capture: CameraSession
  private let onStarted: @Sendable () -> Void
  private let onFinished: @Sendable (_ usable: Bool, _ codeName: String?) -> Void

  init(
    capture: CameraSession,
    onStarted: @escaping @Sendable () -> Void,
    onFinished: @escaping @Sendable (_ usable: Bool, _ codeName: String?) -> Void
  ) {
    self.capture = capture
    self.onStarted = onStarted
    self.onFinished = onFinished
  }

  func fileOutput(
    _ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
    from connections: [AVCaptureConnection]
  ) {
    onStarted()
  }

  func fileOutput(
    _ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
    from connections: [AVCaptureConnection], error: (any Error)?
  ) {
    capture.recordingEnded()
    finish(usable: isUsableRecording(error), codeName: error.map(captureCodeName))
  }

  /// The recording ended, or never began.
  func finish(usable: Bool, codeName: String?) {
    onFinished(usable, codeName)
  }
}

/// The capture session and the queue it is set up, started and stopped on. Its members are
/// touched on `queue` only, but for the session handed to the preview layer, which it reads from
/// the main thread as AVFoundation allows. The microphone is in the session only from a recording
/// with sound's start, once the movie output can take it, to that recording's end.
final class CameraSession: @unchecked Sendable {
  /// How a bind ended, with the device bound for the rotation that follows it.
  enum Outcome: @unchecked Sendable {
    case bound(device: AVCaptureDevice, canFlip: Bool)
    case failed(typeName: String)
  }

  let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "com.nyx.nyxchat.camera")
  private let photoOutput = AVCapturePhotoOutput()
  private let movieOutput = AVCaptureMovieFileOutput()
  private var videoInput: AVCaptureDeviceInput?
  /// Makes the microphone's input as a recording with sound starts; nil when there is none.
  private let microphone: @Sendable () -> AVCaptureInput?
  /// The microphone's input while it is in the session.
  private var audioInput: AVCaptureInput?
  /// Starts the session again when it stopped on an error, which would leave the preview frozen.
  private var runtimeErrorObserver: (any NSObjectProtocol)?

  /// - Parameter microphone: makes the microphone's input as a recording with sound starts; nil
  ///   when there is none to be had. The device's microphone by default.
  init(
    microphone: @escaping @Sendable () -> AVCaptureInput? = { CameraSession.deviceMicrophone() }
  ) {
    self.microphone = microphone
    runtimeErrorObserver = NotificationCenter.default.addObserver(
      forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
    ) { [weak self] notification in
      guard let self, Self.restarts(after: notification) else { return }
      queue.async { [self] in
        if videoInput != nil && !session.isRunning { session.startRunning() }
      }
    }
  }

  /// Whether the session starts again after this runtime error: only when the media services were
  /// reset, which is what stops a session that is still bound. Any other error would only fail
  /// again at once.
  static func restarts(after notification: Notification) -> Bool {
    (notification.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset
  }

  deinit {
    if let runtimeErrorObserver { NotificationCenter.default.removeObserver(runtimeErrorObserver) }
  }

  /// Binds `lens` with `mode`'s output in place of what was bound, and runs the session.
  func bind(lens: CameraLens, mode: CameraMode, completion: @escaping @Sendable (Outcome) -> Void) {
    queue.async { [self] in
      completion(configure(lens: lens, mode: mode))
    }
  }

  /// Stops the session and lets its inputs and outputs go.
  func unbind() {
    queue.async { [self] in
      if session.isRunning { session.stopRunning() }
      session.beginConfiguration()
      removeAll()
      session.commitConfiguration()
    }
  }

  fileprivate func capturePhoto(angle: CGFloat?, delegate: PhotoDelegate) {
    queue.async { [self] in
      guard session.outputs.contains(photoOutput),
        let connection = photoOutput.connection(with: .video), connection.isActive
      else {
        delegate.finish(.failed(codeName: "NotBound"))
        return
      }
      if let angle, connection.isVideoRotationAngleSupported(angle) {
        connection.videoRotationAngle = angle
      }
      // CAPTURE_MODE_MINIMIZE_LATENCY, as a JPEG, as `ImageCapture` delivers it
      let settings =
        photoOutput.availablePhotoCodecTypes.contains(.jpeg)
        ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        : AVCapturePhotoSettings()
      settings.photoQualityPrioritization = .speed
      photoOutput.capturePhoto(with: settings, delegate: delegate)
    }
  }

  func startRecording(
    to url: URL, withAudio: Bool, limitMs: Int64, angle: CGFloat?, delegate: RecordingDelegate
  ) {
    queue.async { [self] in
      guard session.outputs.contains(movieOutput),
        let connection = movieOutput.connection(with: .video), connection.isActive,
        !movieOutput.isRecording
      else {
        delegate.finish(usable: false, codeName: "NotBound")
        return
      }
      // The microphone goes in only for a recording that starts; its end takes it out
      // (`RecordingDelegate`)
      setAudio(withAudio)
      if let angle, connection.isVideoRotationAngleSupported(angle) {
        connection.videoRotationAngle = angle
      }
      movieOutput.maxRecordedDuration = CMTime(value: max(limitMs, 1), timescale: 1_000)
      // The output's own metadata stays out; the preparer scrubs what the writer adds
      movieOutput.metadata = []
      movieOutput.startRecording(to: url, recordingDelegate: delegate)
    }
  }

  func stopRecording() {
    queue.async { [self] in
      if movieOutput.isRecording { movieOutput.stopRecording() }
    }
  }

  /// Takes the microphone out of the session: the recording has ended.
  func recordingEnded() {
    queue.async { [self] in
      setAudio(false)
    }
  }

  /// How much the recording under way has, in milliseconds; 0 when none runs.
  func recordedMs() async -> Int64 {
    await onQueue { [self] in
      let duration = movieOutput.recordedDuration
      let seconds = duration.isNumeric ? CMTimeGetSeconds(duration) : 0
      return seconds.isFinite ? Int64((seconds * 1_000).rounded()) : 0
    }
  }

  /// What `body` answers, run on `queue`.
  func onQueue<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      queue.async {
        continuation.resume(returning: body())
      }
    }
  }

  /// The camera of `lens` and `mode`'s output in the session, which runs; the failure's name when
  /// either cannot be had.
  private func configure(lens: CameraLens, mode: CameraMode) -> Outcome {
    session.beginConfiguration()
    removeAll()
    let position: AVCaptureDevice.Position = lens == .back ? .back : .front
    guard
      let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    else {
      session.commitConfiguration()
      return .failed(typeName: "NoCamera")
    }
    let input: AVCaptureDeviceInput
    do {
      input = try AVCaptureDeviceInput(device: device)
    } catch {
      session.commitConfiguration()
      return .failed(typeName: errorTypeName(error))
    }
    guard session.canAddInput(input) else {
      session.commitConfiguration()
      return .failed(typeName: "InputRefused")
    }
    switch mode {
    case .photo:
      session.sessionPreset = .photo
    case .video:
      // Quality.HD, falling back as `FallbackStrategy.lowerQualityOrHigherThan(Quality.HD)` does
      session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
    }
    session.addInput(input)
    videoInput = input
    let output: AVCaptureOutput = mode == .photo ? photoOutput : movieOutput
    guard session.canAddOutput(output) else {
      removeAll()
      session.commitConfiguration()
      return .failed(typeName: "OutputRefused")
    }
    session.addOutput(output)
    // Neither CameraX use case mirrors the front camera: only the preview does
    if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = false
    }
    session.commitConfiguration()
    if !session.isRunning { session.startRunning() }
    return .bound(device: device, canFlip: Self.hasBackAndFrontCameras())
  }

  /// Adds the microphone for a recording with sound, and takes it out for one without and once a
  /// recording ends. On `queue` only.
  func setAudio(_ enabled: Bool) {
    if enabled, audioInput == nil {
      guard let input = microphone() else { return }
      session.beginConfiguration()
      if session.canAddInput(input) {
        session.addInput(input)
        audioInput = input
      }
      session.commitConfiguration()
    } else if !enabled, let input = audioInput {
      session.beginConfiguration()
      session.removeInput(input)
      audioInput = nil
      session.commitConfiguration()
    }
  }

  /// Takes every input and output out of the session, inside a configuration.
  private func removeAll() {
    for input in session.inputs { session.removeInput(input) }
    for output in session.outputs { session.removeOutput(output) }
    videoInput = nil
    audioInput = nil
  }

  /// The device's microphone as an input; nil when there is none or it cannot be opened.
  static func deviceMicrophone() -> AVCaptureInput? {
    guard let microphone = AVCaptureDevice.default(for: .audio) else { return nil }
    return try? AVCaptureDeviceInput(device: microphone)
  }

  /// Whether the device has both a back and a front camera: `hasCamera(DEFAULT_BACK_CAMERA) &&
  /// hasCamera(DEFAULT_FRONT_CAMERA)`.
  private static func hasBackAndFrontCameras() -> Bool {
    let positions = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
    ).devices.map(\.position)
    return positions.contains(.back) && positions.contains(.front)
  }
}
