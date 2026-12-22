/// The deflate streams and the CRC-32 the PNG builders write, where nyx-android's tests call
/// `java.util.zip.Deflater` and `CRC32`: a copy of NyxBlobCryptoTests' `TestDeflate` (NyxCore), for
/// the tests of NyxKit, since one test target cannot import another.
///
/// The streams hold stored blocks only (RFC 1951 §3.2.4): valid deflate data, which any inflater
/// reads back, but not the bytes `Deflater` writes.
public enum TestDeflate {
  /// `data` as raw deflate data.
  public static func raw(_ data: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    var start = 0
    repeat {
      let count = min(data.count - start, 0xFFFF)
      let final: UInt8 = start + count == data.count ? 1 : 0
      // BFINAL, BTYPE 00 (stored), then LEN and NLEN, little-endian
      out.append(final)
      out += [
        UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8(~count >> 8 & 0xFF),
      ]
      out += data[start..<start + count]
      start += count
    } while start < data.count
    return out
  }

  /// `data` in the zlib format (RFC 1950), the form `Deflater()` gives it: a header, the raw
  /// deflate data, and the Adler-32 of `data`, big-endian.
  public static func zlib(_ data: [UInt8]) -> [UInt8] {
    var a: UInt32 = 1
    var b: UInt32 = 0
    for byte in data {
      a = (a + UInt32(byte)) % 65_521
      b = (b + a) % 65_521
    }
    let adler = b << 16 | a
    // CM 8 (deflate), a 32 KiB window, no dictionary, FCHECK making the pair a multiple of 31
    return [0x78, 0x01] + raw(data)
      + (0..<4).map { UInt8(truncatingIfNeeded: adler >> (24 - 8 * $0)) }
  }

  /// The CRC-32 of `parts` in turn (ISO 3309, as PNG uses it): `CRC32().update` on each.
  public static func crc32(_ parts: [UInt8]...) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for part in parts {
      for byte in part {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
      }
    }
    return ~crc
  }
}
