import AVFoundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// The camera permission and the validation of a scanned connection code: the port of
/// nyx-android's `data/repository/QrScanRepositoryImpl.kt`. The camera itself is the scanning
/// screen's, which reads it directly, as Android's `CameraPreview` composable does.
public final class QrScanRepositoryImpl: QrScanRepository {
  private let authorizationStatus: @Sendable () -> AVAuthorizationStatus
  private let hasCamera: @Sendable () -> Bool

  /// The repository over the system's camera permission and devices.
  public convenience init() {
    self.init(
      authorizationStatus: { AVCaptureDevice.authorizationStatus(for: .video) },
      hasCamera: { AVCaptureDevice.default(for: .video) != nil })
  }

  init(
    authorizationStatus: @escaping @Sendable () -> AVAuthorizationStatus,
    hasCamera: @escaping @Sendable () -> Bool
  ) {
    self.authorizationStatus = authorizationStatus
    self.hasCamera = hasCamera
  }

  /// `granted` once the user has allowed the camera, `denied` in every other state, as Android's
  /// `checkSelfPermission` answers `PERMISSION_DENIED` both before the user was asked and after a
  /// refusal: whether to ask, or to send the user to Settings, is the screen's call.
  public func getCameraPermissionState() async throws -> CameraPermissionState {
    switch authorizationStatus() {
    case .authorized: .granted
    default: .denied
    }
  }

  /// The permission as it stands: the scanning screen makes the request, as Android's
  /// `CameraPreview` does, and this reads the state it left.
  public func requestCameraPermission() async throws -> CameraPermissionState {
    try await getCameraPermissionState()
  }

  /// Yields `.loading` to say scanning has started, and stays open until the caller stops
  /// iterating. The codes come from the scanning screen, which reads the camera itself.
  public func startScanning() -> AsyncStream<AppResult<QrScanResult>> {
    AsyncStream { continuation in
      continuation.yield(.loading)
    }
  }

  /// Nothing to stop here: the scanning screen releases the camera.
  public func stopScanning() async throws {}

  /// Whether `code` is a Nyx connection payload.
  ///
  /// The payload is the JSON object `InviteRepositoryImpl.generateInviteLink` writes:
  /// `{"did": "did:peer:…", "nonce": "<32 hex characters>", "name": "<display name>", "rk":
  /// {"ik": …, "otk": …, "caps": …, "kh": …}}`, where `rk` holds the inviter's two 32-byte keys, the
  /// capability byte and the SHA-256 of its ML-KEM key.
  ///
  /// Every field is checked before the scan flow acts on it: the DID is fed straight into DIDComm
  /// packing and the nonce is echoed back to the inviter, so an arbitrary string has no business
  /// getting that far. Never an error: a code that is not a payload is `false`.
  public func validateConnectionCode(_ code: String) async -> AppResult<Bool> {
    .success(Self.isValidConnectionPayload(code))
  }

  public func hasCameraHardware() async throws -> Bool {
    hasCamera()
  }

  private static func isValidConnectionPayload(_ code: String) -> Bool {
    if AndroidText.isBlank(code) || LinkCodec.isLink(code) { return false }

    guard let json = try? JSONObject(parsing: code) else { return false }

    // Compared and counted in UTF-16 code units, as Kotlin's startsWith and length do
    let did = json.optString("did")
    let prefix = AppConstants.Invite.didPeerPrefix
    if !did.utf16.starts(with: prefix.utf16) { return false }
    if did.utf16.count <= prefix.utf16.count { return false }

    if !isNonce(json.optString("nonce")) { return false }

    let name = json.optString("name")
    if AndroidText.isBlank(name) || name.utf16.count > AppConstants.Invite.maxQRNameLength {
      return false
    }

    // The keys the Olm session starts from: two 32-byte keys, the capability byte and the 32-byte
    // fingerprint of the ML-KEM key
    if InviteKeys.decode(code: code) == nil { return false }

    return true
  }

  /// Android's `^[0-9a-f]{32}$`, matched whole: a nonce is 16 random bytes as lower-case hex.
  ///
  /// Lower case only is deliberate: the nonce is the literal storage key of the pending-connection
  /// record, so an upper-case variant would pass validation and then never resolve to a record.
  private static func isNonce(_ text: String) -> Bool {
    text.utf16.count == AppConstants.Invite.nonceHexLength
      && text.utf16.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }
}
