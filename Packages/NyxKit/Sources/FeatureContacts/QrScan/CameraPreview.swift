@preconcurrency import AVFoundation
import NyxDesignSystem
import NyxDomain
import SwiftUI
import UIKit

/// The camera the Scan code tab reads QR codes with: the seam of nyx-android's `CameraPreview`
/// composable, whose CameraX preview and ML Kit barcode scanner are `AVQrCodeCamera` here.
///
/// `QrCameraController` decides when it runs; a test hands the controller a fake.
@MainActor
public protocol QrCodeCamera: AnyObject {
  /// Whether the user has allowed the camera.
  var isAuthorized: Bool { get }

  /// Asks the user for the camera when they have not decided yet, and answers whether it is
  /// allowed. Once the user has decided the system asks no more, and the answer comes at once.
  func requestAccess() async -> Bool

  /// Starts the camera. `onCode` gets the text of each QR code it reads, on the main actor, until
  /// `stop()`.
  func start(onCode: @escaping @MainActor (String) -> Void)

  /// Stops the camera. No code reaches the `onCode` of `start(onCode:)` after this.
  func stop()

  /// A view that shows what the camera sees, filling its bounds.
  func makePreviewView() -> UIView
}

/// The device's back camera as a `QrCodeCamera`: an `AVCaptureSession` with an
/// `AVCaptureMetadataOutput` that reads QR codes only.
///
/// The session holds no video data or photo output, so no frame of the camera is kept: the
/// metadata output hands on the decoded text alone. The session is set up the first time the
/// camera starts, and set up, started and stopped on a queue of its own, as AVFoundation asks;
/// making the camera sets up nothing, so a view can make one on every pass.
@MainActor
public final class AVQrCodeCamera: NSObject, QrCodeCamera {
  private let capture = CaptureSession()
  private var onCode: (@MainActor (String) -> Void)?

  public override init() {
    super.init()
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

  public func start(onCode: @escaping @MainActor (String) -> Void) {
    self.onCode = onCode
    capture.start(delegate: self)
  }

  public func stop() {
    onCode = nil
    capture.stop()
  }

  public func makePreviewView() -> UIView {
    let view = PreviewView()
    view.previewLayer?.session = capture.session
    view.previewLayer?.videoGravity = .resizeAspectFill
    view.backgroundColor = .black
    return view
  }

  private func deliver(_ codes: [String]) {
    guard let onCode else { return }
    for code in codes { onCode(code) }
  }

  /// A view whose layer is the session's preview.
  private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    /// The view's layer, which is of `layerClass`.
    var previewLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
  }
}

extension AVQrCodeCamera: AVCaptureMetadataOutputObjectsDelegate {
  public nonisolated func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    // The text of each QR code read, and nothing of the frame it was read from.
    let codes = metadataObjects.compactMap {
      ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue
    }
    // The delegate's queue is the main queue.
    MainActor.assumeIsolated { deliver(codes) }
  }
}

/// The capture session and the queue it is set up, started and stopped on. Its members are
/// touched on `queue` only, but for the session handed to the preview layer, which it reads from
/// the main thread as AVFoundation allows.
final class CaptureSession: @unchecked Sendable {
  let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "com.nyx.nyxchat.qr-camera")
  /// Whether the session has its input and output; touched on `queue` only.
  private var isConfigured = false
  /// Whether the scanner is on screen: `start` was called and `stop` was not since. Touched on
  /// `queue` only.
  private var wantsRunning = false
  /// Starts the session again when it stopped on an error, which would leave the preview frozen.
  private var runtimeErrorObserver: (any NSObjectProtocol)?

  init() {
    runtimeErrorObserver = NotificationCenter.default.addObserver(
      forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
    ) { [weak self] notification in
      guard let self, Self.restarts(after: notification) else { return }
      queue.async { [self] in
        if wantsRunning && isConfigured && !session.isRunning { session.startRunning() }
      }
    }
  }

  /// Whether the session starts again after this runtime error: only when the media services were
  /// reset, which is what stops a session that is still wanted. Any other error would only fail
  /// again at once.
  static func restarts(after notification: Notification) -> Bool {
    (notification.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset
  }

  deinit {
    if let runtimeErrorObserver { NotificationCenter.default.removeObserver(runtimeErrorObserver) }
  }

  func start(delegate: any AVCaptureMetadataOutputObjectsDelegate & Sendable) {
    queue.async { [self] in
      wantsRunning = true
      if !isConfigured {
        isConfigured = configure(delegate: delegate)
      }
      if isConfigured && !session.isRunning {
        session.startRunning()
      }
    }
  }

  func stop() {
    queue.async { [self] in
      wantsRunning = false
      if session.isRunning {
        session.stopRunning()
      }
    }
  }

  /// The camera a code is read with: the virtual device that hands over to the ultra-wide lens when
  /// the phone is held too close for the wide one, then the plainer ones.
  private static func backCamera() -> AVCaptureDevice? {
    let types: [AVCaptureDevice.DeviceType] = [
      .builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera,
    ]
    for type in types {
      if let device = AVCaptureDevice.default(type, for: .video, position: .back) { return device }
    }
    return AVCaptureDevice.default(for: .video)
  }

  /// How far in to zoom so that a code of `minimumCodeSize` millimetres filling `previewFill` of
  /// the view is still in focus at the camera's closest focus distance: WWDC21 session 10047's
  /// formula, as AVCamBarcode and Threema apply it. 1 when the camera does not say (`-1`) or
  /// focuses that close already, and never more than `maximumCloseFocusZoom`.
  ///
  /// `fieldOfView` is the active format's, which on a virtual device is the widest lens's (zoom 1)
  /// while the zoom this returns is counted from `start`, where the wide lens takes over; the
  /// angle is narrowed by `start` to the one the code is seen through.
  static func closeFocusZoom(
    minimumFocusDistance: Int, fieldOfView: Float, start: CGFloat = 1
  ) -> CGFloat {
    guard minimumFocusDistance > 0, fieldOfView > 0, start >= 1 else { return 1 }
    let widest = Double(fieldOfView) / 2 * .pi / 180
    let halfAngle = atan(tan(widest) / Double(start))
    let subjectDistance = (minimumCodeSize / previewFill) / tan(halfAngle)
    return min(max(Double(minimumFocusDistance) / subjectDistance, 1), maximumCloseFocusZoom)
  }

  /// The code's smallest side in millimetres, Threema's `minimumCodeSize`.
  static let minimumCodeSize = 40.0
  /// The part of the view a held code fills.
  static let previewFill = 0.8
  /// The most the close focus asks for, Threema's cap, halved: past it the preview reads as zoomed in.
  static let maximumCloseFocusZoom = 2.0

  /// Where a virtual device starts. When its ultra-wide lens focuses (the Pro models from iPhone 13
  /// on, down to a few centimetres) it starts at 1, so the device hands over to that lens by itself
  /// when the phone is held close. An ultra-wide lens of fixed focus (iPhone 12 and earlier, and the
  /// iPhone 13, 14 and 15 that are not Pro) would only show a blur up close, so the device starts at
  /// its first hand-over, on the wide lens. The lens is asked, never the model.
  private static func startZoom(of device: AVCaptureDevice) -> CGFloat {
    let ultraWide = device.constituentDevices.first { $0.deviceType == .builtInUltraWideCamera }
    if let ultraWide, ultraWide.isFocusModeSupported(.continuousAutoFocus) { return 1 }
    return device.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat($0.doubleValue) } ?? 1
  }

  /// Sets up what a phone held up to another phone's screen needs: a zoom that keeps the code in
  /// focus, focus and exposure metered on the middle of the view, and continuous focus kept near.
  private func prepareForClose(_ device: AVCaptureDevice) {
    guard (try? device.lockForConfiguration()) != nil else { return }
    defer { device.unlockForConfiguration() }

    let start = Self.startZoom(of: device)
    // Started on the wide lens, the code is focused by it, not by the ultra-wide the virtual
    // device's own distance may belong to
    let lens =
      start > 1
      ? device.constituentDevices.first { $0.deviceType == .builtInWideAngleCamera } ?? device
      : device
    let closeFocus = Self.closeFocusZoom(
      minimumFocusDistance: lens.minimumFocusDistance,
      fieldOfView: device.activeFormat.videoFieldOfView, start: start)
    device.videoZoomFactor = min(
      max(start * closeFocus, device.minAvailableVideoZoomFactor),
      device.maxAvailableVideoZoomFactor)

    if device.isAutoFocusRangeRestrictionSupported {
      device.autoFocusRangeRestriction = .near
    }
    let centre = CGPoint(x: 0.5, y: 0.5)
    if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = centre }
    if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = centre }
    // A point of interest alone starts nothing: the modes say it again
    if device.isFocusModeSupported(.continuousAutoFocus) {
      device.focusMode = .continuousAutoFocus
    }
    if device.isExposureModeSupported(.continuousAutoExposure) {
      device.exposureMode = .continuousAutoExposure
    }
  }

  /// The back camera as the input, Android's `CameraSelector.DEFAULT_BACK_CAMERA`, and a metadata
  /// output for QR codes, its results on the main queue.
  ///
  /// - Returns: false when the device has no camera the session can take.
  private func configure(delegate: any AVCaptureMetadataOutputObjectsDelegate) -> Bool {
    session.beginConfiguration()
    defer { session.commitConfiguration() }

    guard
      let device = Self.backCamera(),
      let input = try? AVCaptureDeviceInput(device: device),
      session.canAddInput(input)
    else { return false }
    session.addInput(input)
    // A dense code needs the pixels: 1080p where the camera has it, else the session's own preset.
    if session.canSetSessionPreset(.hd1920x1080) {
      session.sessionPreset = .hd1920x1080
    }
    prepareForClose(device)

    let output = AVCaptureMetadataOutput()
    guard session.canAddOutput(output) else { return false }
    session.addOutput(output)
    output.setMetadataObjectsDelegate(delegate, queue: .main)
    // Set once the output is in the session, which makes the types available.
    if output.availableMetadataObjectTypes.contains(.qr) {
      output.metadataObjectTypes = [.qr]
    }
    return true
  }
}

/// What a `QrCodeCamera` sees, filling the view: the preview of nyx-android's `CameraPreview`.
public struct QrCameraPreview: UIViewRepresentable {
  let camera: any QrCodeCamera

  public init(camera: any QrCodeCamera) {
    self.camera = camera
  }

  public func makeUIView(context: Context) -> UIView {
    camera.makePreviewView()
  }

  public func updateUIView(_ uiView: UIView, context: Context) {}
}
