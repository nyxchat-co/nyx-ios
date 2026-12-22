import NyxBlobCrypto

/// Whether a picked image is animated, read from its own bytes (`docs/protocols/attachments.md`,
/// "On the device": an animated GIF or WebP goes as a file, never as a re-encoded photo):
/// nyx-android's `data/attachments/media/AnimatedImages.kt`, rule for rule. `ImageReencoder` asks
/// here before ImageIO sees the bytes, and then takes ImageIO's own answer too (more than one frame
/// of a GIF, WebP or PNG), which also covers HEIF and AVIF sequences.
///
/// - PNG: an `acTL` chunk before the first `IDAT` (an APNG).
/// - GIF: a second image descriptor, whatever its extensions say.
/// - WebP: the animation flag of a `VP8X` chunk, or an `ANIM` or `ANMF` chunk.
///
/// A structure that breaks off answers "still": the decoder then reads what it can of it. It reads
/// lengths and markers only and allocates nothing in proportion to the image.
public enum AnimatedImages {
  /// Whether the first `length` bytes of `bytes`, sniffed as `format`, hold an animated image.
  public static func isAnimated(_ bytes: [UInt8], length: Int, format: SniffedType) -> Bool {
    bytes.withUnsafeBytes { isAnimated($0, length: length, format: format) }
  }

  /// Whether the first `length` bytes of `bytes`, sniffed as `format`, hold an animated image.
  /// A `length` past the end of `bytes` reads to its end.
  public static func isAnimated(
    _ bytes: UnsafeRawBufferPointer,
    length: Int,
    format: SniffedType
  ) -> Bool {
    let length = max(0, min(length, bytes.count))
    switch format {
    case .png: return isAnimatedPng(bytes, length)
    case .gif: return isAnimatedGif(bytes, length)
    case .webp: return isAnimatedWebp(bytes, length)
    default: return false
    }
  }

  // MARK: - PNG

  private static let pngSignatureSize = 8
  private static let pngChunkHeaderSize = 8
  private static let pngCrcSize = 4

  private static func isAnimatedPng(_ bytes: UnsafeRawBufferPointer, _ length: Int) -> Bool {
    var position = pngSignatureSize
    while position + pngChunkHeaderSize <= length {
      let chunkLength = bigEndian32(bytes, position)
      if isAscii(bytes, position + 4, "acTL") { return true }
      if isAscii(bytes, position + 4, "IDAT") { return false }
      position += pngChunkHeaderSize + chunkLength + pngCrcSize
    }
    return false
  }

  // MARK: - GIF

  /// The signature and the logical screen descriptor.
  private static let gifHeaderSize = 13

  /// The logical screen descriptor's packed byte, which says whether a global colour table follows.
  private static let gifScreenPacked = 10

  /// An image descriptor: the separator, its position and size, and its packed byte.
  private static let gifImageDescriptorSize = 10
  private static let gifImagePacked = 9

  private static let gifImage: UInt8 = 0x2C
  private static let gifExtension: UInt8 = 0x21

  /// Walks the blocks after the header: a second image descriptor before the trailer makes it
  /// animated.
  private static func isAnimatedGif(_ bytes: UnsafeRawBufferPointer, _ length: Int) -> Bool {
    guard length >= gifHeaderSize else { return false }
    var position = gifHeaderSize + colourTableSize(bytes[gifScreenPacked])
    var frames = 0
    while position < length {
      switch bytes[position] {
      case gifImage:
        frames += 1
        if frames > 1 { return true }
        if position + gifImageDescriptorSize >= length { return false }
        // The descriptor, its local colour table, and the LZW minimum code size before the data
        let dataStart =
          position + gifImageDescriptorSize + colourTableSize(bytes[position + gifImagePacked]) + 1
        guard let next = afterSubBlocks(bytes, length, dataStart) else { return false }
        position = next
      case gifExtension:
        // The introducer and the label, then the extension's sub-blocks
        guard let next = afterSubBlocks(bytes, length, position + 2) else { return false }
        position = next
      default:
        // The trailer, or something no decoder reads past
        return false
      }
    }
    return false
  }

  /// The bytes of the colour table that a packed byte announces: three for each of its 2^(n+1)
  /// entries, or none.
  private static func colourTableSize(_ packed: UInt8) -> Int {
    packed & 0x80 != 0 ? 3 << (Int(packed & 0x07) + 1) : 0
  }

  /// Where the sub-blocks that start at `start` end, past their zero-length terminator; nil when
  /// they break off.
  private static func afterSubBlocks(
    _ bytes: UnsafeRawBufferPointer,
    _ length: Int,
    _ start: Int
  ) -> Int? {
    var position = start
    while position < length {
      let size = Int(bytes[position])
      position += 1 + size
      if size == 0 { return position }
    }
    return nil
  }

  // MARK: - WebP

  /// `RIFF`, the file size and `WEBP`.
  private static let webpHeaderSize = 12
  private static let riffChunkHeaderSize = 8

  /// The animation bit of the `VP8X` flags.
  private static let vp8xAnimation: UInt8 = 0x02

  private static func isAnimatedWebp(_ bytes: UnsafeRawBufferPointer, _ length: Int) -> Bool {
    var position = webpHeaderSize
    while position + riffChunkHeaderSize <= length {
      let size = littleEndian32(bytes, position + 4)
      if isAscii(bytes, position, "ANIM") || isAscii(bytes, position, "ANMF") { return true }
      if isAscii(bytes, position, "VP8X") && position + riffChunkHeaderSize < length
        && bytes[position + riffChunkHeaderSize] & vp8xAnimation != 0
      {
        return true
      }
      // A chunk of odd size is padded to an even one
      position += riffChunkHeaderSize + size + (size & 1)
    }
    return false
  }

  // MARK: - Bytes

  /// Whether the four bytes at `index` are the ASCII `type`: Android compares the bytes read as
  /// US-ASCII, where a byte above 0x7F is never a letter of a type.
  private static func isAscii(_ bytes: UnsafeRawBufferPointer, _ index: Int, _ type: StaticString)
    -> Bool
  {
    let utf8 = UnsafeRawBufferPointer(start: type.utf8Start, count: type.utf8CodeUnitCount)
    return bytes[index..<index + utf8.count].elementsEqual(utf8)
  }

  /// Four bytes, big-endian, as an unsigned value: Android's `Int` masked to a `Long`.
  private static func bigEndian32(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> Int {
    Int(bytes[index]) << 24 | Int(bytes[index + 1]) << 16 | Int(bytes[index + 2]) << 8
      | Int(bytes[index + 3])
  }

  /// Four bytes, little-endian, as an unsigned value.
  private static func littleEndian32(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> Int {
    Int(bytes[index]) | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2]) << 16
      | Int(bytes[index + 3]) << 24
  }
}
