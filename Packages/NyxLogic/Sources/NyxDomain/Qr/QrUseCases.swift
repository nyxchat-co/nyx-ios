import Foundation
import NyxFoundation

// The QR scanning use cases: nyx-android's `domain/qr/usecase`. Each turns what the repository
// throws or reports into an error type, which the scanning screen maps to its own text.
// `CancellationError` is thrown on, where Kotlin's `catch (e: Exception)` would turn a
// `CancellationException` into an error result too.

/// Whether the device has a camera: nyx-android's `CheckCameraHardwareUseCase`. A device without
/// one gets the scanning screen without the camera.
public struct CheckCameraHardwareUseCase: UseCase {
  public enum Result: Sendable, Hashable {
    case success(hasCameraHardware: Bool)
    case error(ErrorType)

    public enum ErrorType: String, Sendable, Hashable, CaseIterable {
      case hardwareCheckFailed = "HARDWARE_CHECK_FAILED"
      case unknownError = "UNKNOWN_ERROR"
    }
  }

  private let qrScanRepository: any QrScanRepository

  public init(qrScanRepository: any QrScanRepository) {
    self.qrScanRepository = qrScanRepository
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ params: Void = ()) async throws -> Result {
    do {
      return .success(hasCameraHardware: try await qrScanRepository.hasCameraHardware())
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(.hardwareCheckFailed)
    }
  }
}

/// The camera permission now.
public struct GetCameraPermissionStateUseCase: UseCase {
  public enum Result: Sendable, Hashable {
    case success(permissionState: CameraPermissionState)
    case error(ErrorType)

    public enum ErrorType: String, Sendable, Hashable, CaseIterable {
      case permissionCheckFailed = "PERMISSION_CHECK_FAILED"
      case unknownError = "UNKNOWN_ERROR"
    }
  }

  private let qrScanRepository: any QrScanRepository

  public init(qrScanRepository: any QrScanRepository) {
    self.qrScanRepository = qrScanRepository
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ params: Void = ()) async throws -> Result {
    do {
      return .success(permissionState: try await qrScanRepository.getCameraPermissionState())
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(.permissionCheckFailed)
    }
  }
}

/// The camera permission after the scanning screen's request: nyx-android's
/// `RequestCameraPermissionUseCase`. The request itself is the screen's to make; this reads the
/// state it left.
public struct RequestCameraPermissionUseCase: UseCase {
  public enum Result: Sendable, Hashable {
    case success(permissionState: CameraPermissionState)
    case error(ErrorType)

    public enum ErrorType: String, Sendable, Hashable, CaseIterable {
      case permissionRequestFailed = "PERMISSION_REQUEST_FAILED"
      case unknownError = "UNKNOWN_ERROR"
    }
  }

  private let qrScanRepository: any QrScanRepository

  public init(qrScanRepository: any QrScanRepository) {
    self.qrScanRepository = qrScanRepository
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ params: Void = ()) async throws -> Result {
    do {
      return .success(permissionState: try await qrScanRepository.requestCameraPermission())
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(.permissionRequestFailed)
    }
  }
}

/// Starts QR scanning: nyx-android's `StartQrScanningUseCase`. The stream says scanning has
/// started; the codes themselves come from the scanning screen's camera.
public struct StartQrScanningUseCase: UseCase {
  public enum Result: Sendable {
    case success(scanResults: AsyncStream<AppResult<QrScanResult>>)
    case error(ErrorType)

    public enum ErrorType: String, Sendable, Hashable, CaseIterable {
      case cameraAccessFailed = "CAMERA_ACCESS_FAILED"
      case scanningFailed = "SCANNING_FAILED"
      case unknownError = "UNKNOWN_ERROR"
    }
  }

  private let qrScanRepository: any QrScanRepository

  public init(qrScanRepository: any QrScanRepository) {
    self.qrScanRepository = qrScanRepository
  }

  /// Never an error on iOS: the repository's `startScanning()` cannot fail, where Android's
  /// catch would turn a throw into `scanningFailed`.
  public func callAsFunction(_ params: Void = ()) async throws -> Result {
    .success(scanResults: qrScanRepository.startScanning())
  }
}

/// Stops QR scanning.
public struct StopQrScanningUseCase: UseCase {
  public enum Result: Sendable, Hashable {
    case success
    case error(ErrorType)

    public enum ErrorType: String, Sendable, Hashable, CaseIterable {
      case stopScanningFailed = "STOP_SCANNING_FAILED"
      case unknownError = "UNKNOWN_ERROR"
    }
  }

  private let qrScanRepository: any QrScanRepository

  public init(qrScanRepository: any QrScanRepository) {
    self.qrScanRepository = qrScanRepository
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ params: Void = ()) async throws -> Result {
    do {
      try await qrScanRepository.stopScanning()
      return .success
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(.stopScanningFailed)
    }
  }
}

/// Whether a scanned code is a connection code.
public struct ValidateConnectionCodeUseCase: UseCase {
  public enum Result: Sendable, Hashable {
    case success(isValid: Bool)
    case error(ErrorType)

    public enum ErrorType: String, Sendable, Hashable, CaseIterable {
      case validationFailed = "VALIDATION_FAILED"
      case invalidFormat = "INVALID_FORMAT"
      case unknownError = "UNKNOWN_ERROR"
    }
  }

  private let qrScanRepository: any QrScanRepository

  public init(qrScanRepository: any QrScanRepository) {
    self.qrScanRepository = qrScanRepository
  }

  /// `validationFailed` for an error the repository reports, `unknownError` for a loading result.
  ///
  /// - Throws: `CancellationError` when the repository reports the validation as cancelled.
  public func callAsFunction(_ params: String) async throws -> Result {
    switch try await qrScanRepository.validateConnectionCode(params).rethrowingCancellation() {
    case .success(let isValid): .success(isValid: isValid)
    case .error: .error(.validationFailed)
    case .loading: .error(.unknownError)
    }
  }
}
