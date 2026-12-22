/// Reads the records of an archive body from an input that is already the decrypting stream.
///
/// Every structural problem, and a stream that ends before its END record, is
/// `ArchiveError.corrupt`. What the input throws passes through as it is: the caller knows whether
/// the source or the cipher raised it. Records of an unknown type are skipped and counted, the
/// reader rule that lets a newer writer add types a version-1 reader ignores.
public final class ArchiveReader {
  /// A record the reader gives out.
  public enum Record {
    case data(type: Int, payload: [UInt8])

    /// A file's bytes: `content` is valid until the next `next()`, which skips what is left of it.
    case media(name: String, size: Int64, content: any ArchiveInput)

    /// The end of the archive, with the record count its writer wrote.
    case end(declaredCount: Int64)
  }

  private let input: any ArchiveInput
  private var current: MediaStream?
  private var ended = false

  /// Records seen so far, unknown ones included, END not included.
  public private(set) var recordCount: Int64 = 0

  public init(input: any ArchiveInput) {
    self.input = input
  }

  /// The next known record. After `.end` the input must be at its end, or this throws.
  ///
  /// - Precondition: the last record given out was not `.end`.
  /// - Throws: `ArchiveError.corrupt` for a structural problem, a cut-short record, a count that
  ///   differs from the END record's or bytes after it; what the input throws.
  public func next() throws -> Record {
    precondition(!ended, "The archive already ended")
    try current?.skipRest()
    current = nil
    while true {
      let frame = try input.readExactly(5)
      let type = Int(frame[0])
      let length =
        Int64(frame[1]) << 24 | Int64(frame[2]) << 16 | Int64(frame[3]) << 8 | Int64(frame[4])
      switch type {
      case RecordType.media:
        recordCount += 1
        return try readMediaHeader(length: length)
      case RecordType.end:
        guard length == 8 else { throw ArchiveError.corrupt }
        let declared = try input.readExactly(8).reduce(Int64(0)) { $0 << 8 | Int64($1) }
        guard declared == recordCount else { throw ArchiveError.corrupt }
        guard try input.readUpTo(1).isEmpty else { throw ArchiveError.corrupt }
        ended = true
        return .end(declaredCount: declared)
      case RecordType.manifest, RecordType.rows, RecordType.navia, RecordType.prefs:
        guard length <= Int64(ArchiveWriter.maxDataRecordBytes) else { throw ArchiveError.corrupt }
        let payload = try input.readExactly(Int(length))
        recordCount += 1
        return .data(type: type, payload: payload)
      default:
        try skip(length)
        recordCount += 1
      }
    }
  }

  private func readMediaHeader(length: Int64) throws -> Record {
    guard length >= Int64(ArchiveWriter.mediaFixedBytes) + 1 else { throw ArchiveError.corrupt }
    let nameLengthBytes = try input.readExactly(2)
    let nameLength = Int(nameLengthBytes[0]) << 8 | Int(nameLengthBytes[1])
    guard nameLength != 0, Int64(ArchiveWriter.mediaFixedBytes + nameLength) <= length else {
      throw ArchiveError.corrupt
    }
    let name = String(decoding: try input.readExactly(nameLength), as: UTF8.self)
    let size = try input.readExactly(8).reduce(Int64(0)) { $0 << 8 | Int64($1) }
    guard size >= 0, Int64(ArchiveWriter.mediaFixedBytes + nameLength) + size == length else {
      throw ArchiveError.corrupt
    }
    let stream = MediaStream(reader: self, remaining: size)
    current = stream
    return .media(name: name, size: size, content: stream)
  }

  private func skip(_ count: Int64) throws {
    var remaining = count
    var scratch = [UInt8](repeating: 0, count: ArchiveWriter.copyBufferBytes)
    while remaining > 0 {
      let wanted = Int(min(Int64(scratch.count), remaining))
      let read = try scratch.withUnsafeMutableBytes { bytes in
        try input.read(into: UnsafeMutableRawBufferPointer(rebasing: bytes[..<wanted]))
      }
      if read == 0 { throw ArchiveError.corrupt }
      remaining -= Int64(read)
    }
  }

  /// The bytes of one media record: a read past its end is the end, and an input that ends early is
  /// corrupt.
  private final class MediaStream: ArchiveInput {
    private unowned let reader: ArchiveReader
    private var remaining: Int64

    init(reader: ArchiveReader, remaining: Int64) {
      self.reader = reader
      self.remaining = remaining
    }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
      if buffer.isEmpty || remaining <= 0 { return 0 }
      let wanted = Int(min(Int64(buffer.count), remaining))
      let read = try reader.input.read(
        into: UnsafeMutableRawBufferPointer(rebasing: buffer[..<wanted]))
      if read == 0 { throw ArchiveError.corrupt }
      remaining -= Int64(read)
      return read
    }

    func skipRest() throws {
      if remaining > 0 {
        let count = remaining
        remaining = 0
        try reader.skip(count)
      }
    }
  }
}
