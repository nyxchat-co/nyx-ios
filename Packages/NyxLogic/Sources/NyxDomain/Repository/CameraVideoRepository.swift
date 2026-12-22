/// The videos the in-app camera records (`docs/protocols/attachments.md`, "On the device"): each
/// one is written raw to a fresh file under the app's `tmp/`, never to the photo library, and is
/// addressed like a picked source, by a source URI string, so the composer and the send path treat
/// it as any other item. The preparer transcodes it and deletes the raw file once the item is
/// encrypted.
///
/// The raw file is deleted when the user removes the item, at the app lock and at every start; an
/// item whose recording is gone fails as "Source no longer available".
public protocol CameraVideoRepository: Sendable {
  /// A fresh file for the camera to record into, and the source URI it is kept under from then
  /// on; nil when none can be made. The file does not exist yet: the camera creates it.
  func newRecording() async throws -> CameraVideoTarget?

  /// The recording under `sourceUri` is finished: its length in bytes, or nil when it is gone,
  /// empty, or was never handed out by `newRecording()`. A nil deletes what is left of it.
  func finish(sourceUri: String) async throws -> Int64?

  /// Deletes the recording under `sourceUri`, if there is one.
  func discard(sourceUri: String)
}
