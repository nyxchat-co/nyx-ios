/// Hand-built JPEG headers: SOI, a JFIF APP0, one quantisation table, a frame header, the start of
/// a scan and EOI. Enough for anything that reads JPEG headers; nothing here decodes pixels.
/// The port of nyx-android's test `data/attachments/crypto/TestJpeg.kt`, byte for byte: a copy of
/// NyxBlobCryptoTests' `TestJpeg` (NyxCore), for the tests of NyxKit.
public enum TestJpeg {
  public static func header(
    width: Int,
    height: Int,
    sofMarker: UInt8 = 0xC0,
    withFrame: Bool = true,
    padding: Int = 0
  ) -> [UInt8] {
    var out: [UInt8] = [0xFF, 0xD8]
    // APP0 JFIF, 16 bytes
    out += segment(0xE0, Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0])
    // DQT, one 8-bit table
    out += segment(0xDB, [0] + [UInt8](repeating: 1, count: 64))
    if padding > 0 { out += segment(0xFE, [UInt8](repeating: 0x20, count: padding)) }
    if withFrame {
      out += segment(
        sofMarker,
        [8, byte(height >> 8), byte(height), byte(width >> 8), byte(width), 1, 1, 0x11, 0]
      )
    }
    // SOS, a few entropy-coded bytes, EOI
    out += segment(0xDA, [1, 1, 0, 0, 0x3F, 0])
    out += [0x12, 0x34, 0xFF, 0xD9]
    return out
  }

  private static func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
    let length = payload.count + 2
    return [0xFF, marker, byte(length >> 8), byte(length)] + payload
  }

  /// The low byte of `value`, as Kotlin's `Int.toByte()` keeps it.
  private static func byte(_ value: Int) -> UInt8 {
    UInt8(truncatingIfNeeded: value)
  }
}
