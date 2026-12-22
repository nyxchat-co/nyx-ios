/// The payload of a `0x03` record, one entry of Navia's storage: `u16 category length | category |
/// u16 key length | key | u32 value length | value`, the value as raw bytes. The port of what
/// nyx-android's `BackupExporter.naviaRecord` writes and `BackupImporter.parseNavia` reads.
///
/// The record holds secrets; the value is a plain `[UInt8]` that the caller drops when it is
/// done, with no promise that the bytes are wiped.
public struct NaviaRecord: Sendable, Equatable {
  public var category: String
  public var key: String
  public var value: [UInt8]

  public init(category: String, key: String, value: [UInt8]) {
    self.category = category
    self.key = key
    self.value = value
  }

  /// The payload.
  ///
  /// - Throws: `ArchiveWriteError.invalidArgument` for a category or key over 65535 bytes, which
  ///   Android's `writeShort` would cut to its low 16 bits.
  public func encoded() throws -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(value.count + category.utf8.count + key.utf8.count + 8)
    for text in [category, key] {
      let bytes = Array(text.utf8)
      guard bytes.count <= 0xFFFF else { throw ArchiveWriteError.invalidArgument }
      out += ArchiveWriter.bigEndian16(bytes.count) + bytes
    }
    out += ArchiveHeader.bigEndian(UInt32(value.count)) + value
    return out
  }

  /// The record `payload` holds. Bytes after the value are ignored.
  ///
  /// - Parameter allowedCategories: when given, a category outside it is corrupt, read before the
  ///   key, as the importer's check of `NaviaCategory.CARRIED` is.
  /// - Throws: `ArchiveError.corrupt` for a cut-short record, a value length beyond the payload or
  ///   a category not allowed.
  public static func decoded(from payload: [UInt8], allowedCategories: Set<String>? = nil) throws
    -> NaviaRecord
  {
    var offset = 0
    func take(_ count: Int) throws -> ArraySlice<UInt8> {
      guard count >= 0, count <= payload.count - offset else { throw ArchiveError.corrupt }
      defer { offset += count }
      return payload[offset..<(offset + count)]
    }
    func text() throws -> String {
      let length = try take(2).reduce(0) { $0 << 8 | Int($1) }
      return String(decoding: try take(length), as: UTF8.self)
    }
    let category = try text()
    if let allowedCategories,
      !allowedCategories.contains(where: { $0.utf8.elementsEqual(category.utf8) })
    {
      throw ArchiveError.corrupt
    }
    let key = try text()
    let length = try take(4).reduce(0) { $0 << 8 | Int($1) }
    // A length with the top bit set is negative in Kotlin's `readInt`, which is corrupt too
    guard length <= Int(Int32.max) else { throw ArchiveError.corrupt }
    return NaviaRecord(category: category, key: key, value: Array(try take(length)))
  }
}
