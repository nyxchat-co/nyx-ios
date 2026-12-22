/// Still WebP files written in the tests, where nyx-android's call `Bitmap.compress` with
/// `WEBP_LOSSY`: ImageIO reads WebP but has no encoder for it.
///
/// `lossless` writes a lossless (`VP8L`) bitstream, RFC 9649: no transform, no colour cache, one
/// group of prefix codes, each a simple code of one or two symbols, so a picture whose every
/// channel holds at most two values (`TestImages.cornered`) costs one bit per channel that varies.
public enum TestWebp {
  /// `bitmap` as a simple-format WebP: `RIFF`, `WEBP` and one `VP8L` chunk.
  ///
  /// - Precondition: each of the bitmap's alpha, red, green and blue channels holds at most two
  ///   values, and each side is 1 to 16 384 pixels.
  public static func lossless(_ bitmap: TestBitmap) -> [UInt8] {
    precondition((1...16_384).contains(bitmap.width) && (1...16_384).contains(bitmap.height))
    // The order the codes are read in: green, red, blue, alpha (and the distance code)
    let shifts: [UInt32] = [8, 16, 0, 24]
    let symbols = shifts.map { shift in
      Array(Set(bitmap.pixels.map { Int($0 >> shift & 0xFF) })).sorted()
    }
    precondition(symbols.allSatisfy { $0.count <= 2 }, "TestWebp takes two values a channel")

    var bits = BitWriter()
    bits.write(0x2F, 8)  // signature
    bits.write(bitmap.width - 1, 14)
    bits.write(bitmap.height - 1, 14)
    let alphaUsed = symbols[3] != [0xFF]
    bits.write(alphaUsed ? 1 : 0, 1)
    bits.write(0, 3)  // version
    bits.write(0, 1)  // no transform
    bits.write(0, 1)  // no colour cache
    bits.write(0, 1)  // no meta prefix codes
    for channel in symbols { writeSimpleCode(&bits, channel) }
    writeSimpleCode(&bits, [0])  // distance, unused
    for pixel in bitmap.pixels {
      for (index, shift) in shifts.enumerated() where symbols[index].count == 2 {
        // Two codes of one bit: the smaller symbol is 0, the larger 1
        bits.write(Int(pixel >> shift & 0xFF) == symbols[index][1] ? 1 : 0, 1)
      }
    }
    return TestImages.riffWebp(TestImages.riffChunk("VP8L", bits.bytes))
  }

  /// A simple prefix code of the one or two `symbols`, sorted.
  private static func writeSimpleCode(_ bits: inout BitWriter, _ symbols: [Int]) {
    bits.write(1, 1)  // simple code
    bits.write(symbols.count - 1, 1)
    if symbols[0] < 2 {
      bits.write(0, 1)  // the first symbol in one bit
      bits.write(symbols[0], 1)
    } else {
      bits.write(1, 1)  // the first symbol in eight bits
      bits.write(symbols[0], 8)
    }
    if symbols.count == 2 { bits.write(symbols[1], 8) }
  }
}

/// Bits packed into bytes from the least significant bit up, as VP8L reads them.
private struct BitWriter {
  private(set) var bytes: [UInt8] = []
  private var used = 0

  /// The low `count` bits of `value`, the lowest first.
  mutating func write(_ value: Int, _ count: Int) {
    for bit in 0..<count {
      if used % 8 == 0 { bytes.append(0) }
      if value >> bit & 1 == 1 { bytes[bytes.count - 1] |= UInt8(1 << (used % 8)) }
      used += 1
    }
  }
}
