/// Hand-built PNG headers: the signature, an IHDR naming any size, one small IDAT and IEND, with
/// correct CRCs. Enough for anything that reads PNG headers; the IDAT holds one row of zeros, far
/// less than the header promises, so nothing here is an image of the size it names.
///
/// The port of nyx-android's test `data/attachments/decode/TestPng.kt`: a copy of
/// NyxBlobCryptoTests' `TestPng` (NyxCore), for the tests of NyxKit. Its IDAT is zlib data from
/// `TestDeflate` rather than `Deflater`'s, so that one chunk's bytes differ.
public enum TestPng {
  private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  /// An 8-bit RGBA header of `width` × `height`.
  public static func header(width: Int, height: Int) -> [UInt8] {
    var out = signature
    let ihdr =
      TestImages.bigEndian32(width) + TestImages.bigEndian32(height)
      + [
        8,  // bit depth
        6,  // colour type: RGBA
        0,  // compression
        0,  // filter
        0,  // interlace
      ]
    out += TestImages.chunk("IHDR", ihdr)
    out += TestImages.chunk(
      "IDAT", TestDeflate.zlib([UInt8](repeating: 0, count: 1 + 4 * min(width, 16))))
    out += TestImages.chunk("IEND", [])
    return out
  }
}
