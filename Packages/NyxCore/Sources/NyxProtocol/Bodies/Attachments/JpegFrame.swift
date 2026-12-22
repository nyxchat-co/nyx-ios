/// The frame header of a JPEG: its size, and whether it is baseline (SOF0). nyx-android's
/// `JpegFrame` and `MediaSniffer.jpegFrame`, the check
/// a descriptor's `thumb` is held to.
public struct JpegFrame: Sendable, Equatable {
  public var width: Int
  public var height: Int
  public var isBaseline: Bool

  public init(width: Int, height: Int, isBaseline: Bool) {
    self.width = width
    self.height = height
    self.isBaseline = isBaseline
  }

  /// SOF segment: length (2), precision (1), height (2), width (2), component count (1).
  private static let sofMinimumLength = 8

  /// The frame header of the JPEG in `bytes`, found by walking its marker segments from SOI to
  /// the first SOF marker. Nil when `bytes` is not a JPEG, ends first, reaches a scan or EOI
  /// before any frame, or carries a malformed segment length.
  ///
  /// Only headers are read: this decodes no pixel, so it is safe on peer bytes.
  public static func read(_ bytes: [UInt8]) -> JpegFrame? {
    guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
    var position = 2
    while position < bytes.count {
      guard bytes[position] == 0xFF else { return nil }
      // A marker may be preceded by any number of 0xFF fill bytes.
      while position < bytes.count, bytes[position] == 0xFF { position += 1 }
      guard position < bytes.count else { return nil }
      let marker = bytes[position]
      position += 1
      switch marker {
      // Markers without a length: TEM and the restart markers.
      case 0x01, 0xD0...0xD7: continue
      // A second SOI, EOI or the start of a scan, all before any frame.
      case 0xD8, 0xD9, 0xDA: return nil
      default: break
      }
      guard position + 2 <= bytes.count else { return nil }
      let length = unsignedShort(bytes, position)
      guard length >= 2, position + length <= bytes.count else { return nil }
      if isStartOfFrame(marker) {
        guard length >= sofMinimumLength else { return nil }
        return JpegFrame(
          width: unsignedShort(bytes, position + 5),
          height: unsignedShort(bytes, position + 3),
          isBaseline: marker == 0xC0
        )
      }
      position += length
    }
    return nil
  }

  /// SOF0 to SOF15, except DHT (C4), JPG (C8) and DAC (CC), which share the range.
  private static func isStartOfFrame(_ marker: UInt8) -> Bool {
    (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
  }

  private static func unsignedShort(_ bytes: [UInt8], _ offset: Int) -> Int {
    Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
  }
}
