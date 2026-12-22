import Foundation

/// Photos the in-app camera takes, held in memory until they are sent
/// (`docs/protocols/attachments.md`, "On the device", "Camera photos": the frame stays in memory
/// and is re-encoded straight into the cipher; no file is written).
///
/// A kept photo is addressed like a picked source, by a source URI string, so the composer and the
/// send path treat it as any other item; the preparer reads it from memory and drops it once the
/// item is encrypted. The app lock drops every kept photo, and so does a process death: an item
/// whose photo is gone fails as "Source no longer available".
public protocol CapturedPhotoRepository: Sendable {
  /// Keeps `jpeg`, a frame as the camera delivered it, turned by `rotationDegrees` clockwise so it
  /// is upright, and returns the source URI it is kept under; nil when the frame cannot be read.
  /// `jpeg` is zeroed either way: its bytes belong to this repository from the call on.
  func keep(jpeg: inout Data, rotationDegrees: Int) async throws -> String?

  /// Drops the photo kept under `sourceUri`, if any, zeroing its bytes.
  func discard(sourceUri: String)
}
