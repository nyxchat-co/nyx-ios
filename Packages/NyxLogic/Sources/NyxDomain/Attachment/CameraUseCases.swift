import Foundation

// MARK: - Camera video

/// A fresh file for the in-app camera to record a video into (`docs/protocols/attachments.md`, "On
/// the device", "Camera video"), outside the photo library and every backup. Nil when none can be
/// made.
public struct StartCameraVideoUseCase: NoParamsUseCase {
  private let cameraVideos: any CameraVideoRepository

  public init(cameraVideos: any CameraVideoRepository) {
    self.cameraVideos = cameraVideos
  }

  public func callAsFunction() async throws -> CameraVideoTarget? {
    try await cameraVideos.newRecording()
  }
}

/// A video the in-app camera finished recording, as the composer holds it: nyx-android's
/// `KeptCameraVideo`.
public struct KeptCameraVideo: Sendable, Hashable {
  /// The `video` item, addressed by the recording's source URI.
  public var item: OutgoingAttachment
  /// The raw recording's length in bytes, for the chip.
  public var size: Int64

  public init(item: OutgoingAttachment, size: Int64) {
    self.item = item
    self.size = size
  }
}

/// Keeps a video the in-app camera finished recording as a `video` item the composer can send
///; the preparer transcodes it when the message goes. nyx-android's
/// `KeepCameraVideoUseCase`. Nil when the recording is gone or empty; nothing is kept then.
public struct KeepCameraVideoUseCase: UseCase {
  private let cameraVideos: any CameraVideoRepository

  public init(cameraVideos: any CameraVideoRepository) {
    self.cameraVideos = cameraVideos
  }

  /// - Parameter params: the recording's source URI.
  public func callAsFunction(_ params: String) async throws -> KeptCameraVideo? {
    guard let size = try await cameraVideos.finish(sourceUri: params) else { return nil }
    return KeptCameraVideo(item: OutgoingAttachment(sourceUri: params, kind: .video), size: size)
  }
}

/// Deletes a camera recording the user removed from the composer, one the camera abandoned, or one
/// the composer leaves behind unsent, so the raw video does not outlive the selection.
public struct DiscardCameraVideoUseCase: Sendable {
  private let cameraVideos: any CameraVideoRepository

  public init(cameraVideos: any CameraVideoRepository) {
    self.cameraVideos = cameraVideos
  }

  public func callAsFunction(sourceUri: String) {
    cameraVideos.discard(sourceUri: sourceUri)
  }
}

// MARK: - Camera photos

/// A frame the in-app camera delivered.
///
/// Its description leaves the bytes out of any log.
public struct CapturedPhotoParams: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The frame's JPEG bytes, as the camera wrote them; the use case takes them over and they are
  /// zeroed once kept.
  public var jpeg: Data
  /// The clockwise turn that makes the frame upright.
  public var rotationDegrees: Int

  public init(jpeg: Data, rotationDegrees: Int) {
    self.jpeg = jpeg
    self.rotationDegrees = rotationDegrees
  }

  public var description: String { "CapturedPhotoParams(rotationDegrees=\(rotationDegrees))" }

  public var debugDescription: String { description }
}

/// Keeps a photo the in-app camera took, in memory, as an `image` item the composer can send
/// (`docs/protocols/attachments.md`, "On the device"): nyx-android's `KeepCapturedPhotoUseCase`.
/// Nil when the frame cannot be read; nothing is kept then.
///
/// The parameters are `inout`, as Android's array is shared: the repository zeroes `jpeg` in the
/// caller's value, not in a copy of it.
public struct KeepCapturedPhotoUseCase: Sendable {
  private let capturedPhotos: any CapturedPhotoRepository

  public init(capturedPhotos: any CapturedPhotoRepository) {
    self.capturedPhotos = capturedPhotos
  }

  public func callAsFunction(_ params: inout CapturedPhotoParams) async throws
    -> OutgoingAttachment?
  {
    let rotationDegrees = params.rotationDegrees
    guard
      let sourceUri = try await capturedPhotos.keep(
        jpeg: &params.jpeg, rotationDegrees: rotationDegrees)
    else { return nil }
    return OutgoingAttachment(sourceUri: sourceUri, kind: .image)
  }
}

/// Drops a kept camera photo the user removed from the composer, or one the composer leaves
/// behind unsent, so its bytes do not outlive the selection: nyx-android's
/// `DiscardCapturedPhotoUseCase`.
public struct DiscardCapturedPhotoUseCase: Sendable {
  private let capturedPhotos: any CapturedPhotoRepository

  public init(capturedPhotos: any CapturedPhotoRepository) {
    self.capturedPhotos = capturedPhotos
  }

  public func callAsFunction(sourceUri: String) {
    capturedPhotos.discard(sourceUri: sourceUri)
  }
}
