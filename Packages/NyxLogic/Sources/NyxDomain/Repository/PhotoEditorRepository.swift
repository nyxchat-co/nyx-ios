import CoreGraphics
import Foundation

/// What the photo editor reads and writes (A13): the pending photo it edits and the picture it
/// hands back. Neither touches the disk: the photo is read through the same decode path as a picked
/// photo's re-encode, and the edited picture leaves as the bytes of a camera frame, which the
/// composer keeps in memory (`CapturedPhotoRepository`).
public protocol PhotoEditorRepository: Sendable {
  /// The photo under `sourceUri` as a bitmap at a capped working size, upright; nil when it cannot
  /// be edited: it is animated, cannot be decoded, or its source is gone.
  func open(sourceUri: String) async -> CGImage?

  /// `edited` as a JPEG without any metadata, ready for `CapturedPhotoRepository.keep`; nil when
  /// it cannot be written.
  func encode(_ edited: CGImage) async -> Data?
}
