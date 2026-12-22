import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation

/// What `PickedSourceInspector` asks of the video transcoder (`docs/protocols/attachments.md`, "On
/// the device"): whether its probe, which decodes no frame, refuses a video as longer than 15
/// minutes. nyx-android's inspector calls `VideoTranscoder.probe` and reads a `Refused(TOO_LONG)`;
/// on iOS the transcoder is reached through this port.
public protocol VideoLengthProbe: Sendable {
  /// Whether the probe of `source` refuses it as longer than the media limit for video. False
  /// when it reads the video as shorter, and when it reads nothing: the preparer then probes it
  /// again and refuses it there.
  func isTooLong(_ source: String) async -> Bool
}

/// `PickedSourceRepository` over the picked sources: the attach sheet's reading of a pick before
/// its row exists (`docs/protocols/attachments.md`, "On the device").
///
/// The first `MediaSniffer.headSize` bytes say whether the pick is a still-image format at all; an
/// MP4 or QuickTime file, or a pick the provider types `video/…` (a WebM, a 3GP), is
/// `PickedSourceKind.video`, and anything else is `PickedSourceKind.other`, with nothing more
/// read. A GIF, WebP or PNG is read further, up to 16 MiB, for the animation marks
/// `AnimatedImages` looks for (a second GIF frame, WebP's animation flag or `ANIM` chunk, an
/// APNG's `acTL`); a JPEG, HEIF or AVIF is never animated by those marks, so nothing more of it is
/// read. An animated file whose second frame lies past the cap passes as still here and is refused
/// by the preparer instead ("Couldn't prepare this item"), never sent with its own bytes; HEIF and
/// AVIF sequences are left to the preparer the same way.
///
/// A source that cannot be opened or read is `PickedSourceKind.other`: a photo picked that way is
/// still an `image`, so the preparer reads it again and fails it when it still cannot, and the
/// sheet does not have to say why. What is read is zeroed. The provider's name and size go to the
/// composer's chip; no URI or name reaches a log.
///
/// A video's length is read by the transcoder's own probe (`isTooLongVideo(uri:)`), which decodes
/// no frame, so the sheet refuses one over 15 minutes by the same rule the preparer applies
///.
public final class PickedSourceInspector: PickedSourceRepository {
  /// The most of a GIF, WebP or PNG read for its animation marks.
  static let maxInspectedBytes = 16 * 1024 * 1024

  private static let initialBufferBytes = 256 * 1024

  /// The still-image formats the preparer re-encodes (`ImageReencoder`).
  private static let stillFormats: Set<SniffedType> = [.jpeg, .png, .gif, .webp, .heif, .avif]

  /// The video formats the bytes tell apart; the transcoder reads others the provider types as
  /// video too.
  private static let videoFormats: Set<SniffedType> = [.mp4, .quicktime]

  /// A provider's media type for a video.
  private static let videoTypePrefix = "video/"

  /// The formats whose own bytes say whether they are animated (`AnimatedImages`).
  private static let animatableFormats: Set<SniffedType> = [.png, .gif, .webp]

  private let sources: any AttachmentSources
  private let probe: any VideoLengthProbe

  public init(sources: any AttachmentSources, probe: any VideoLengthProbe) {
    self.sources = sources
    self.probe = probe
  }

  public func inspect(uri: String) async throws -> PickedSource {
    let description = sources.describe(uri)
    let kind = try kindOf(uri, description.mediaType)
    return PickedSource(kind: kind, size: description.size, displayName: description.displayName)
  }

  public func isTooLongVideo(uri: String) async throws -> Bool {
    let tooLong = await probe.isTooLong(uri)
    try Task.checkCancellation()
    return tooLong
  }

  /// What the bytes say, or a video when they say nothing and the provider types it as one.
  private func kindOf(_ uri: String, _ mediaType: String?) throws -> PickedSourceKind {
    let kind = try kindByBytes(uri)
    if kind == .other, let mediaType, mediaType.utf16.starts(with: Self.videoTypePrefix.utf16) {
      return .video
    }
    return kind
  }

  /// Any failure to open or read the source reads as `.other`; only a cancellation goes on.
  private func kindByBytes(_ uri: String) throws -> PickedSourceKind {
    let kind: PickedSourceKind
    do {
      kind = try kindOf(try sources.open(uri))
    } catch {
      try Task.checkCancellation()
      return .other
    }
    return kind
  }

  private func kindOf(_ source: any BlobByteSource) throws -> PickedSourceKind {
    var head = [UInt8](repeating: 0, count: MediaSniffer.headSize)
    defer { head.zeroAll() }
    let headLength = try Self.readUpTo(source, &head)
    let format = MediaSniffer.sniff(head, length: headLength)
    if Self.videoFormats.contains(format) { return .video }
    if !Self.stillFormats.contains(format) { return .other }
    if !Self.animatableFormats.contains(format) { return .stillImage }

    // The rest, up to the cap, for the animation marks
    guard let buffer = ZeroingBuffer(capacity: max(headLength, Self.initialBufferBytes)) else {
      return .other
    }
    head.withUnsafeBytes { buffer.append(UnsafeRawBufferPointer(rebasing: $0[0..<headLength])) }
    defer { buffer.zero() }
    while buffer.count < Self.maxInspectedBytes {
      if buffer.free == 0 {
        guard buffer.grow(to: min(buffer.capacity * 2, Self.maxInspectedBytes)) else {
          return .other
        }
      }
      if try buffer.read(from: source, limit: buffer.free) == 0 { break }
    }
    return buffer.withUnsafeBytes {
      AnimatedImages.isAnimated($0, length: $0.count, format: format)
    }
      ? .animatedImage : .stillImage
  }

  /// Fills `target` from `source` as far as it goes; how many bytes it read.
  private static func readUpTo(_ source: any BlobByteSource, _ target: inout [UInt8]) throws
    -> Int
  {
    var filled = 0
    while filled < target.count {
      let count = try target.withUnsafeMutableBytes {
        try source.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[filled...]))
      }
      if count == 0 { break }
      filled += count
    }
    return filled
  }
}
