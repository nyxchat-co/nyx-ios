import NyxDomain

/// What each `MediaQuality` means to the encoders (`docs/protocols/attachments.md`, "On the
/// device"): the long edge a photo or a video is brought down to, the JPEG quality of a photo and
/// the video bitrate ceiling. Pure.
///
/// Both levels re-encode every item and drop its metadata, so a level changes sizes and quality
/// only. A bigger long edge never scales anything up, and the size limits that hold for `standard`
/// hold for `hd` too: a photo over 10 MiB is encoded at `standard` instead (`ItemPreparer`), and a
/// video's bitrate still fits its length into 95 MiB (`AVFoundationVideoTranscoder.videoBitRate`).
enum MediaEncodings {
  /// How a photo is encoded: its long edge at most `maxLongEdge` px, a JPEG at `jpegQuality`.
  struct Photo: Hashable, Sendable {
    let maxLongEdge: Int
    let jpegQuality: Int
  }

  /// How a video is encoded: its long edge at most `maxLongEdge` px, its video bitrate at most
  /// `maxBitRate` bit/s.
  struct Video: Hashable, Sendable {
    let maxLongEdge: Int
    let maxBitRate: Int
  }

  static func photo(_ quality: MediaQuality) -> Photo {
    switch quality {
    case .standard:
      Photo(maxLongEdge: ImageReencoder.maxLongEdge, jpegQuality: ImageReencoder.jpegQuality)
    case .hd: Photo(maxLongEdge: hdPhotoLongEdge, jpegQuality: hdJpegQuality)
    }
  }

  static func video(_ quality: MediaQuality) -> Video {
    switch quality {
    case .standard:
      Video(
        maxLongEdge: VideoTranscoderLimits.maxLongEdge,
        maxBitRate: AVFoundationVideoTranscoder.maxVideoBitRate)
    case .hd: Video(maxLongEdge: hdVideoLongEdge, maxBitRate: hdMaxVideoBitRate)
    }
  }

  /// The long edge of an `hd` photo: 4K UHD.
  static let hdPhotoLongEdge = 3_840

  /// The JPEG quality of an `hd` photo.
  static let hdJpegQuality = 92

  /// The long edge of an `hd` video: 1080p.
  static let hdVideoLongEdge = 1_920

  /// The video bitrate ceiling of an `hd` video.
  static let hdMaxVideoBitRate = 6_000_000
}
