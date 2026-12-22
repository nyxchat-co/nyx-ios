import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto

/// Writes a picture as `Format` at a quality into an output: nyx-android's `BitmapEncoder`, which
/// is `Bitmap.compress` outside tests. Here the platform encoder (`platform`) is ImageIO's
/// `CGImageDestination`, writing through a `CGDataConsumer` into the output, and a picture is a
/// `CGImage`, as a `Bitmap` is on Android.
///
/// The platform encoder writes what ImageIO writes, metadata of its own included (see
/// `EncoderMetadataDroppingSink`); the callers leave that out, as Android's callers leave out the
/// ICC profile `Bitmap.compress` writes.
public struct BitmapEncoder: Sendable {
  /// `Bitmap.CompressFormat`: the two formats a re-encoded picture is written in.
  public enum Format: Sendable {
    case jpeg
    case png
  }

  private let body: @Sendable (CGImage, Format, Int, any BlobByteSink) -> Bool

  /// An encoder that runs `body`, which writes the picture as the format at the quality (0 to 100)
  /// into the sink and says whether it did, as `Bitmap.compress` does.
  init(_ body: @escaping @Sendable (CGImage, Format, Int, any BlobByteSink) -> Bool) {
    self.body = body
  }

  /// Writes `image` as `format` at `quality` (0 to 100; PNG ignores it) into `output`; false when
  /// it could not, an error `output` threw included, as `Bitmap.compress` swallows what its stream
  /// throws and returns false.
  func encode(_ image: CGImage, _ format: Format, _ quality: Int, _ output: any BlobByteSink)
    -> Bool
  {
    body(image, format, quality, output)
  }

  /// ImageIO's encoder: `CGImageDestination` for `public.jpeg` at `quality` / 100, or `public.png`,
  /// writing into the output through a `CGDataConsumer`. A write the output refuses stops it, and
  /// `CGImageDestinationFinalize` then fails.
  static let platform = BitmapEncoder { image, format, quality, output in
    let target = ConsumerTarget(output)
    var callbacks = CGDataConsumerCallbacks(
      putBytes: { info, bytes, count in
        guard let info else { return 0 }
        let target = Unmanaged<ConsumerTarget>.fromOpaque(info).takeUnretainedValue()
        return target.write(UnsafeRawBufferPointer(start: bytes, count: count)) ? count : 0
      },
      releaseConsumer: { info in
        guard let info else { return }
        Unmanaged<ConsumerTarget>.fromOpaque(info).release()
      }
    )
    let retained = Unmanaged.passRetained(target)
    guard let consumer = CGDataConsumer(info: retained.toOpaque(), cbks: &callbacks) else {
      // No consumer owns the info pointer, so its release callback never runs: balance it here.
      retained.release()
      return false
    }
    let type: CFString
    let properties: CFDictionary?
    switch format {
    case .jpeg:
      type = "public.jpeg" as CFString
      properties =
        [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary
    case .png:
      type = "public.png" as CFString
      properties = nil
    }
    guard let destination = CGImageDestinationCreateWithDataConsumer(consumer, type, 1, nil) else {
      return false
    }
    CGImageDestinationAddImage(destination, image, properties)
    return CGImageDestinationFinalize(destination) && !target.failed
  }
}

/// What a `CGDataConsumer` of the platform encoder writes into: the output, and whether it refused
/// a write. The consumer calls it from the thread that encodes, one call at a time.
private final class ConsumerTarget {
  private let output: any BlobByteSink
  private(set) var failed = false

  init(_ output: any BlobByteSink) {
    self.output = output
  }

  /// Hands `bytes` to the output; false, from then on, once it threw.
  func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard !failed else { return false }
    do {
      try output.write(bytes)
      return true
    } catch {
      failed = true
      return false
    }
  }
}
