/// The record types of an archive body.
public enum RecordType {
  public static let manifest = 0x01
  public static let rows = 0x02
  public static let navia = 0x03
  public static let prefs = 0x04
  public static let media = 0x05
  public static let end = 0xFF
}

/// Writes the records of an archive body onto an output that is already the encrypting stream.
///
/// A record is `u8 type | u32 len | payload`, integers big-endian. Nothing is buffered beyond one
/// record: a media file streams through `writeMedia(name:size:content:)` chunk by chunk. `finish()`
/// ends the body with the END record that carries the count of records before it, then closes the
/// output, which writes the last AEAD segment. A body that never reaches `finish()` is rejected by
/// the reader, so an aborted write cannot pass for a complete archive.
public final class ArchiveWriter {
  /// A non-media record is read whole, so this caps what a reader holds.
  public static let maxDataRecordBytes = 4 * 1024 * 1024

  /// The fixed part of a media record besides its name: the name length (u16) and the size (u64).
  static let mediaFixedBytes = 2 + 8
  static let copyBufferBytes = 64 * 1024
  private static let maxU32: Int64 = 0xFFFF_FFFF

  private let output: any ArchiveOutput

  /// Records written so far, END not included.
  public private(set) var recordCount: Int64 = 0

  public init(output: any ArchiveOutput) {
    self.output = output
  }

  /// Whether a media file of `size` bytes under a name of `nameBytes` bytes fits one record.
  public static func fitsRecord(nameBytes: Int, size: Int64) -> Bool {
    let (total, overflow) = (Int64(mediaFixedBytes) + Int64(nameBytes)).addingReportingOverflow(
      size)
    return !overflow && total <= maxU32
  }

  /// Writes one record of `type`, which is neither END nor outside 0...255.
  ///
  /// - Throws: `ArchiveWriteError.invalidArgument` for such a type or a payload over
  ///   `maxDataRecordBytes`, before a byte is written; what the output throws.
  public func writeRecord(type: Int, payload: [UInt8]) throws {
    guard (0...0xFF).contains(type), type != RecordType.end else {
      throw ArchiveWriteError.invalidArgument
    }
    guard payload.count <= Self.maxDataRecordBytes else { throw ArchiveWriteError.invalidArgument }
    try writeFrame(type: type, length: Int64(payload.count))
    try output.write(payload)
    recordCount += 1
  }

  /// Writes one media record: `u16 name length | name | u64 size | the file's bytes`.
  ///
  /// - Throws: `ArchiveWriteError.invalidArgument` for a name of no bytes or over 65535, a negative
  ///   size or a size that does not fit one record, before a byte is written;
  ///   `ArchiveWriteError.mediaShorterThanItsSize` when `content` ends before `size` bytes, so a
  ///   file that shrank under the export fails the archive instead of writing a record whose length
  ///   lies; what `content` and the output throw.
  public func writeMedia(name: String, size: Int64, content: some ArchiveInput) throws {
    let nameBytes = Array(name.utf8)
    guard (1...0xFFFF).contains(nameBytes.count), size >= 0,
      Self.fitsRecord(nameBytes: nameBytes.count, size: size)
    else { throw ArchiveWriteError.invalidArgument }
    try writeFrame(
      type: RecordType.media, length: Int64(Self.mediaFixedBytes) + Int64(nameBytes.count) + size)
    try output.write(Self.bigEndian16(nameBytes.count) + nameBytes + Self.bigEndian64(size))
    var buffer = [UInt8](repeating: 0, count: Self.copyBufferBytes)
    var remaining = size
    while remaining > 0 {
      let wanted = Int(min(Int64(buffer.count), remaining))
      let read = try buffer.withUnsafeMutableBytes { bytes in
        try content.read(into: UnsafeMutableRawBufferPointer(rebasing: bytes[..<wanted]))
      }
      if read == 0 { throw ArchiveWriteError.mediaShorterThanItsSize }
      try buffer.withUnsafeBytes { bytes in
        try output.write(UnsafeRawBufferPointer(rebasing: bytes[..<read]))
      }
      remaining -= Int64(read)
    }
    recordCount += 1
  }

  /// Writes END and closes the output.
  public func finish() throws {
    try writeFrame(type: RecordType.end, length: 8)
    try output.write(Self.bigEndian64(recordCount))
    try output.close()
  }

  /// Closes without END, for a write that failed; a failure of the close is dropped.
  public func abort() {
    try? output.close()
  }

  private func writeFrame(type: Int, length: Int64) throws {
    try output.write([UInt8(type)] + ArchiveHeader.bigEndian(UInt32(truncatingIfNeeded: length)))
  }

  static func bigEndian16(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
  }

  static func bigEndian64(_ value: Int64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) }
  }
}
