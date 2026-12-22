import NyxFoundation

/// QR code scanning: the camera permission, the camera's presence and the validation of a scanned
/// code. The camera itself is the scanning screen's, which reads it directly, as nyx-android's
/// `CameraPreview` composable does.
public protocol QrScanRepository: Sendable {
  /// The camera permission now: `granted` once the user has allowed it, `denied` otherwise, also
  /// before the user was asked, as Android's `checkSelfPermission` answers.
  func getCameraPermissionState() async throws -> CameraPermissionState

  /// The camera permission after the request the scanning screen makes, which is the screen's to
  /// make, as on Android: this reads the state it left.
  func requestCameraPermission() async throws -> CameraPermissionState

  /// Signals that scanning has started with `.loading`, and stays open until the caller stops
  /// iterating. The scanned codes come from the scanning screen, not from this stream.
  func startScanning() -> AsyncStream<AppResult<QrScanResult>>

  /// Marks scanning stopped; the scanning screen releases the camera.
  func stopScanning() async throws

  /// Whether `code` is a valid connection code.
  func validateConnectionCode(_ code: String) async -> AppResult<Bool>

  /// Whether the device has a camera.
  func hasCameraHardware() async throws -> Bool
}
