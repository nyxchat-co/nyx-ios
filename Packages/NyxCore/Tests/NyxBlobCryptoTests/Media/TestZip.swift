/// Hand-built ZIP local file headers (APPNOTE 4.3.7). Enough for anything that reads entry names;
/// nothing here deflates, and the CRC-32 and the time are zero, so the same entries always give
/// the same bytes. The port of nyx-android's test `data/attachments/crypto/TestZip.kt`, byte for
/// byte; its `deflated(size)` is `deflatedData(_:)` here, beside the constant `deflated`.
enum TestZip {
  static let stored = 0
  static let deflated = 8

  /// General-purpose bit 3: the sizes follow the data, and the header holds zeros.
  static let dataDescriptor = 0x0008

  static let localSignature: [UInt8] = [0x50, 0x4B, 0x03, 0x04]

  /// One local file header for `name`, followed by `data` as is. With `dataDescriptor` in `flags`
  /// the header's sizes are zero and a data descriptor follows. `compressedSize` is written into
  /// both size fields, by default the size of `data`, or zero with a data descriptor.
  static func entry(
    _ name: String,
    _ data: [UInt8],
    method: Int = deflated,
    flags: Int = 0,
    extra: [UInt8] = [],
    compressedSize: Int64? = nil
  ) -> [UInt8] {
    let nameBytes = ascii(name)
    let size = compressedSize ?? (flags & dataDescriptor == 0 ? Int64(data.count) : 0)
    var header = localSignature
    header += littleEndian16(20)
    header += littleEndian16(flags)
    header += littleEndian16(method)
    header += littleEndian32(0)  // time and date
    header += littleEndian32(0)  // CRC-32, unchecked here
    header += littleEndian32(Int(truncatingIfNeeded: size))
    header += littleEndian32(Int(truncatingIfNeeded: size))
    header += littleEndian16(nameBytes.count)
    header += littleEndian16(extra.count)
    let descriptor: [UInt8] =
      flags & dataDescriptor == 0
      ? [] : [0x50, 0x4B, 0x07, 0x08] + [UInt8](repeating: 0, count: 12)
    return header + nameBytes + extra + data + descriptor
  }

  /// Stand-in deflate output: never inflated, and it never holds a header signature.
  static func deflatedData(_ size: Int) -> [UInt8] {
    (0..<size).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) }
  }

  /// `text` in ISO 8859-1, with `?` for what it cannot hold, as Kotlin's
  /// `toByteArray(Charsets.ISO_8859_1)` writes it.
  static func ascii(_ text: String) -> [UInt8] {
    text.unicodeScalars.map { $0.value <= 0xFF ? UInt8($0.value) : UInt8(ascii: "?") }
  }

  static func littleEndian16(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }

  static func littleEndian32(_ value: Int) -> [UInt8] {
    littleEndian16(value) + littleEndian16(value >> 16)
  }
}
