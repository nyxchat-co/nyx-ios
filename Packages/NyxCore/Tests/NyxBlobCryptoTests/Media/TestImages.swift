/// The metadata a camera or an editor adds to an image, written byte by byte so each test knows
/// exactly what the image carries.
///
/// The part of nyx-android's test `data/attachments/media/TestImages.kt` that the guard tests use:
/// its segment and chunk builders, byte for byte. The rest of it encodes `Bitmap`s and builds EXIF,
/// GIF and WebP inputs for the image re-encoder's tests, which have no counterpart here.
enum TestImages {
  /// The end of a PNG's IHDR chunk: the signature, then length, type, 13 bytes of data and the CRC.
  private static let pngAfterIhdr = 8 + 4 + 4 + 13 + 4

  /// `jpeg` with `segment`, a whole marker segment, right after SOI.
  static func withSegmentAfterSoi(_ jpeg: [UInt8], _ segment: [UInt8]) -> [UInt8] {
    Array(jpeg[0..<2]) + segment + Array(jpeg[2...])
  }

  /// A JPEG marker segment: `FF`, `marker`, the length, `payload`.
  static func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
    let length = payload.count + 2
    return [
      0xFF, marker, UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length),
    ]
      + payload
  }

  /// `png` with a chunk of `type` and `data` right after IHDR.
  static func withChunkAfterIhdr(_ png: [UInt8], _ type: String, _ data: [UInt8]) -> [UInt8] {
    Array(png[0..<pngAfterIhdr]) + chunk(type, data) + Array(png[pngAfterIhdr...])
  }

  /// A PNG chunk with its CRC.
  static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
    let typeBytes = Array(type.utf8)
    let crc = TestDeflate.crc32(typeBytes, data)
    return bigEndian32(data.count) + typeBytes + data + bigEndian32(Int(crc))
  }

  /// The low 32 bits of `value`, big-endian.
  static func bigEndian32(_ value: Int) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
  }
}
