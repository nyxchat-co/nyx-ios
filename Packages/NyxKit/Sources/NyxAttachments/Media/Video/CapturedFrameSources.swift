import NyxBlobCrypto
import NyxProtocol

/// `AttachmentSources` over every kind of source an item is prepared from: a picked item goes to
/// `provider`, a frame the in-app camera kept in memory (`CapturedFrames.scheme`) to
/// `CapturedFrames`, and a video the in-app camera recorded (`CameraVideos.scheme`) to
/// `CameraVideos`. The composer, the item's row and the preparer address them all the same way.
///
/// Neither of the camera's sources has a lasting grant, since neither survives the process
/// (`keepGrant(_:)` says so), and releasing one drops the frame from memory or deletes the
/// recording.
public final class CapturedFrameSources: AttachmentSources {
  private let provider: any AttachmentSources
  private let frames: CapturedFrames
  private let videos: CameraVideos

  public init(provider: any AttachmentSources, frames: CapturedFrames, videos: CameraVideos) {
    self.provider = provider
    self.frames = frames
    self.videos = videos
  }

  public func keepGrant(_ uri: String) -> Bool {
    if CapturedFrames.isCaptureUri(uri) || CameraVideos.isCameraVideoUri(uri) { return false }
    return provider.keepGrant(uri)
  }

  public func releaseGrant(_ uri: String) {
    if CapturedFrames.isCaptureUri(uri) {
      frames.release(uri)
    } else if CameraVideos.isCameraVideoUri(uri) {
      videos.release(uri)
    } else {
      provider.releaseGrant(uri)
    }
  }

  public func isGranted(_ uri: String) -> Bool {
    if CapturedFrames.isCaptureUri(uri) { return frames.isKept(uri) }
    if CameraVideos.isCameraVideoUri(uri) { return videos.isKept(uri) }
    return provider.isGranted(uri)
  }

  public func describe(_ uri: String) -> SourceDescription {
    if CapturedFrames.isCaptureUri(uri) {
      return SourceDescription(
        displayName: nil, mediaType: CapturedFrames.mediaType, size: frames.sizeOf(uri))
    }
    if CameraVideos.isCameraVideoUri(uri) {
      return SourceDescription(
        displayName: nil, mediaType: CameraVideos.mediaType, size: videos.sizeOf(uri))
    }
    return provider.describe(uri)
  }

  public func shownSize(_ uri: String, kind: AttachmentKind) async -> ShownSize? {
    if CapturedFrames.isCaptureUri(uri) { return kind == .image ? frames.shownSize(uri) : nil }
    if CameraVideos.isCameraVideoUri(uri) {
      return kind == .video ? await videos.shownSize(uri) : nil
    }
    return await provider.shownSize(uri, kind: kind)
  }

  public func open(_ uri: String) throws -> any BlobByteSource {
    if CapturedFrames.isCaptureUri(uri) { return try frames.open(uri) }
    if CameraVideos.isCameraVideoUri(uri) { return try videos.open(uri) }
    return try provider.open(uri)
  }
}
