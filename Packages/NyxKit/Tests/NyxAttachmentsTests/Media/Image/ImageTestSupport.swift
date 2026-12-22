import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// What the image tests share: reading pixels, metadata and outcomes back, as nyx-android's tests
/// do with `BitmapFactory`, `ExifInterface` and `Color`.
enum ImageChecks {
  /// Re-encodes `source`; the outcome and a copy of what it encoded, empty when it was refused.
  /// The provider says `source` is `sizeHint` bytes long, its own length unless given.
  static func reencode(
    _ source: [UInt8],
    with reencoder: ImageReencoder = ImageReencoder(),
    sizeHint: Int64?? = .none,
    geometry: ImageGeometry = .chat,
    quality: MediaQuality = .standard
  ) throws -> (ReencodeOutcome, [UInt8]) {
    let hint = sizeHint ?? Int64(source.count)
    let outcome = try reencoder.reencode(
      DataByteSource(Data(source)), sizeHint: hint, geometry: geometry, quality: quality)
    guard case .reencoded(let reencoded) = outcome else { return (outcome, []) }
    return (outcome, reencoded.encoded.withUnsafeBytes { [UInt8]($0) })
  }

  /// The picture an outcome holds, or a test failure.
  static func reencoded(
    _ outcome: ReencodeOutcome,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> ReencodeOutcome.Reencoded {
    guard case .reencoded(let reencoded) = outcome else {
      Issue.record(
        "Refused: \(String(describing: outcome.refusal))", sourceLocation: sourceLocation)
      throw ImageCheckFailure()
    }
    return reencoded
  }

  /// `bytes` decoded as `BitmapFactory.decodeByteArray` decodes them, or a test failure.
  static func decoded(
    _ bytes: [UInt8],
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> TestBitmap {
    try #require(TestImages.decode(bytes), "Not decodable", sourceLocation: sourceLocation)
  }

  /// The properties ImageIO reads from the first image of `bytes`: what `ExifInterface` reads.
  static func properties(_ bytes: [UInt8]) -> [CFString: Any] {
    guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    else { return [:] }
    return properties
  }

  /// Whether `bytes` hold `text` as ASCII anywhere: `String(bytes, US_ASCII).contains(text)`.
  static func contains(_ bytes: [UInt8], _ text: String) -> Bool {
    let needle = Array(text.utf8)
    guard !needle.isEmpty, bytes.count >= needle.count else { return false }
    return (0...bytes.count - needle.count).contains {
      bytes[$0..<$0 + needle.count].elementsEqual(needle)
    }
  }

  static func isRed(_ pixel: UInt32) -> Bool {
    TestImages.Color.redChannel(pixel) > 180 && TestImages.Color.blueChannel(pixel) < 90
  }

  static func isBlue(_ pixel: UInt32) -> Bool {
    TestImages.Color.blueChannel(pixel) > 180 && TestImages.Color.redChannel(pixel) < 90
  }
}

struct ImageCheckFailure: Error {}

/// The bytes of a `Data`, read from the first to the last, counting how many were read:
/// nyx-android's `CountingCopy`.
final class CountingSource: BlobByteSource {
  private let source: DataByteSource
  private(set) var bytesRead = 0

  init(_ bytes: [UInt8]) {
    source = DataByteSource(Data(bytes))
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let count = try source.read(into: buffer)
    bytesRead += count
    return count
  }
}

/// A source that fails after `after` bytes: a provider that broke off.
final class FailingSource: BlobByteSource {
  struct Failure: Error {}

  private let source: DataByteSource
  private var left: Int

  init(_ bytes: [UInt8], after: Int) {
    source = DataByteSource(Data(bytes))
    left = after
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    guard left > 0 else { throw Failure() }
    let count = try source.read(
      into: UnsafeMutableRawBufferPointer(rebasing: buffer[0..<min(buffer.count, left)]))
    left -= count
    return count
  }
}

/// An encoder that writes `bytes` whatever it is given, and says it did: a regressed encoder.
func writingEncoder(_ bytes: @escaping @Sendable (CGImage, BitmapEncoder.Format, Int) -> [UInt8])
  -> BitmapEncoder
{
  BitmapEncoder { image, format, quality, output in
    let written = bytes(image, format, quality)
    do {
      try written.withUnsafeBytes { try output.write($0) }
      return true
    } catch {
      return false
    }
  }
}

/// What the platform encoder writes for `image`, metadata of its own included.
func platformBytes(_ image: CGImage, _ format: BitmapEncoder.Format, _ quality: Int) -> [UInt8] {
  let sink = DataByteSink()
  _ = BitmapEncoder.platform.encode(image, format, quality, sink)
  return [UInt8](sink.data)
}
