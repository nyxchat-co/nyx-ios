import CoreGraphics
import Foundation
import NyxDomain

/// What a probe read of a video before any frame of it is decoded (`docs/protocols/attachments.md`,
/// "On the device", the video row): the coded size, the rotation a player applies to show it
/// upright, and its length.
public struct VideoProbe: Sendable, Hashable {
  /// The coded frame's width, before `rotationDegrees` is applied.
  public let width: Int
  /// The coded frame's height, before `rotationDegrees` is applied.
  public let height: Int
  /// 0, 90, 180 or 270: the clockwise turn a player gives the frame.
  public let rotationDegrees: Int
  public let durationMs: Int64

  public init(width: Int, height: Int, rotationDegrees: Int, durationMs: Int64) {
    self.width = width
    self.height = height
    self.rotationDegrees = rotationDegrees
    self.durationMs = durationMs
  }

  /// The picture's width as it is shown: the coded height for a quarter turn.
  public var displayWidth: Int { rotationDegrees % 180 == 0 ? width : height }

  /// The picture's height as it is shown: the coded width for a quarter turn.
  public var displayHeight: Int { rotationDegrees % 180 == 0 ? height : width }
}

/// Why a picked video is not sent. Each one fails the item; none is tried again. The raw value is
/// the Kotlin name.
public enum VideoRefusal: String, Sendable, Hashable, CaseIterable {
  /// Longer than `VideoTranscoderLimits.maxDurationMs`: refused before any transcoding.
  case tooLong = "TOO_LONG"

  /// The source, or the grant on it, is gone: "Source no longer available".
  case sourceGone = "SOURCE_GONE"

  /// Nothing to send: no video track, a size, rotation or length that does not read, a decoder or
  /// an encoder that failed, or an output that does not read back. "Couldn't prepare this item".
  case failed = "FAILED"
}

/// What `VideoTranscoder.probe(_:)` read.
public enum VideoProbeOutcome: Sendable, Hashable {
  case probed(VideoProbe)
  case refused(VideoRefusal)
}

/// What `VideoTranscoder.transcode(_:into:video:checkpoint:)` came to.
public enum TranscodeOutcome: Sendable, Hashable {
  /// The output's size as it is shown and its length, read back from the output file.
  case transcoded(width: Int, height: Int, durationMs: Int64)

  /// Nothing was kept: the output file is gone.
  case failed(VideoRefusal)
}

/// The transcoder's limits: nyx-android's `VideoTranscoder` companion.
public enum VideoTranscoderLimits {
  /// 15 minutes; a longer input is refused before it is transcoded.
  public static let maxDurationMs = MediaLimits.maxVideoDurationMs

  /// The long edge of the output, as it is shown, at most, at `MediaQuality.standard`.
  public static let maxLongEdge = 1_280
}

/// Turns a video the user picked into the one Nyx sends (`docs/protocols/attachments.md`, "On the
/// device", the video row): H.264 with its long edge at most `VideoTranscoderLimits.maxLongEdge` px
/// (`MediaQuality.hd`: 1 920), AAC-LC audio, a bitrate that fits the length into 95 MiB, and an MP4
/// with every container time zero, no metadata box, and the moov ahead of the samples. The output
/// is plaintext in `tmp/` until the caller encrypts it.
///
/// `AVFoundationVideoTranscoder` is the one outside tests. A source is a source URI string, as the
/// item's row holds it.
public protocol VideoTranscoder: Sendable {
  /// Reads `source`'s size, rotation and length without decoding a frame. More than
  /// `VideoTranscoderLimits.maxDurationMs` is `.tooLong`.
  func probe(_ source: String) async -> VideoProbeOutcome

  /// Transcodes `source`, which `probe(_:)` read as `video`, into `output`, at `quality`.
  /// `checkpoint` runs every so often while it works and throws to stop it, as a cancellation of
  /// the caller does: the transcode stops, `output` is deleted, and the error goes on.
  func transcode(
    _ source: String, into output: URL, video: VideoProbe, quality: MediaQuality,
    checkpoint: @escaping @Sendable () throws -> Void
  ) async throws -> TranscodeOutcome

  /// The first frame of `video`, an output of `transcode`, for its thumbnail; nil when none
  /// decodes.
  func firstFrame(_ video: URL) async -> CGImage?
}
