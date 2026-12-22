import Foundation

/// What the media pipeline needs of the attachment file store (`docs/protocols/attachments.md`, "On
/// the device"): the members of nyx-android's `AttachmentFileStore` that `VoiceRecorder`,
/// `VoiceDrafts` and `CameraVideos` call, with Android's contract.
///
/// - `noBackupFilesDir/attachments/<local uuid>.nyxb` holds the ciphertext of an item, named by a
///   random local id (`newLocalFileName()`, `fileFor(_:)`).
/// - `tmp/` holds the plaintext of a voice note or a video while it is recorded or prepared
///   (`newTmpFile()`, `newTmpVideoFile()`); the first call of a process empties it first, so the
///   leftovers of a process that died go and no file of this process does.
/// - A name under `attachments/` that no row names yet, a voice draft's, is held from the sweep
///   (`hold(_:)`) from before its file exists until a row names it or it is gone (`release(_:)`).
public protocol MediaFileStore: Sendable {
  /// A fresh `.m4a` file under `tmp/`, which is created when it is missing; the file is not.
  func newTmpFile() throws -> URL

  /// A fresh `.mp4` file under `tmp/`, as `newTmpFile()` makes one.
  func newTmpVideoFile() throws -> URL

  /// A fresh file name for a new item's ciphertext: `<random UUID>.nyxb`.
  func newLocalFileName() -> String

  /// The file `localFile` names under `attachments/`.
  ///
  /// - Throws: for a name that is not a single path segment.
  func fileFor(_ localFile: String) throws -> URL

  /// Keeps the sweep away from `localFile` until `release(_:)`.
  func hold(_ localFile: String)

  /// Ends the `hold(_:)` on `localFile`.
  func release(_ localFile: String)
}

/// The geometry the media encoders share.
enum MediaGeometry {
  /// `width` x `height` with the long edge brought to at most `maxLongEdge`, never up, the short
  /// edge rounded to the nearest pixel and at least 1.
  static func fitLongEdge(_ width: Int, _ height: Int, _ maxLongEdge: Int) -> (Int, Int) {
    let long = max(width, height)
    if long <= maxLongEdge { return (width, height) }
    let short = max(1, (min(width, height) * maxLongEdge + long / 2) / long)
    return width >= height ? (maxLongEdge, short) : (short, maxLongEdge)
  }
}
