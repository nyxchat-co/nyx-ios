import Foundation

/// Takes the clock and the metadata boxes out of an MP4 that AVFoundation wrote, in place
/// (`docs/protocols/attachments.md`, "On the device": "`AVAudioRecorder` and `AVAssetWriter` stamp
/// creation dates by default"), so that `ContainerMetadataGuard` passes it as it passes what
/// Android's Media3 muxer writes with `Mp4TimestampData(0, 0)`. Android has no such step: its muxer
/// is told the times.
///
/// - The creation and modification times of the mvhd and of every tkhd and mdhd become zero, in
///   the width of the box's version (32 bits in version 0, 64 in version 1).
/// - Every `udta`, `meta` and `uuid` box, wherever the walk meets it, becomes a `free` box of the
///   same size with its content zeroed, so no offset in the file moves and the chunk offsets stay
///   right.
/// - Every `free` and `skip` box has its content zeroed, as the guard wants the padding.
///
/// The walk descends into the containers of the movie, its tracks, media and sample tables, `dref`,
/// `stsd` and the `mp4a` and visual sample entries, as `Mp4Check` does; any other box is a leaf.
/// The whole tree is read first and written only when it reads: a file that does not (a box
/// shorter than its header or past its parent, a version of mvhd, tkhd or mdhd other than 0 and 1,
/// nesting deeper than `maxDepth`) is left untouched. The samples are not read.
public enum Mp4TimeScrubber {
  /// The deepest box the walk goes to, as deep as the guard's walk goes.
  public static let maxDepth = 16

  /// Scrubs the MP4 at `url` in place.
  ///
  /// - Returns: whether the file read as an MP4 and was scrubbed; false leaves it as it was.
  /// - Throws: an I/O failure, after which the file may be partly scrubbed.
  public static func scrub(fileAt url: URL) throws -> Bool {
    let file = try MediaFile(updating: url)
    var walk = Walk(file: file, length: try file.length())
    guard walk.length > 0, try walk.boxes(from: 0, to: walk.length, depth: 0, topLevel: true)
    else { return false }
    for patch in walk.patches {
      switch patch {
      case .zero(let range):
        try zero(file, range)
      case .free(let typeAt, let content):
        try Array("free".utf8).withUnsafeBytes { try file.write(at: typeAt, $0) }
        try zero(file, content)
      }
    }
    return true
  }

  /// One change the scrub makes, once the walk read the whole tree.
  private enum Patch {
    /// Zero bytes over `range`.
    case zero(Range<Int64>)
    /// The type at `typeAt` becomes `free`, and `content` zero bytes.
    case free(typeAt: Int64, content: Range<Int64>)
  }

  private struct Walk {
    let file: MediaFile
    let length: Int64
    var patches: [Patch] = []
    private var header = [UInt8](repeating: 0, count: 16)

    init(file: MediaFile, length: Int64) {
      self.file = file
      self.length = length
    }

    /// Walks the boxes from `from` to `to`; false when one does not read.
    mutating func boxes(from: Int64, to: Int64, depth: Int, topLevel: Bool) throws -> Bool {
      if depth > maxDepth { return false }
      var position = from
      while position < to {
        guard let box = try box(at: position, limit: to, topLevel: topLevel),
          try visit(box, depth: depth)
        else { return false }
        position = box.end
      }
      return true
    }

    private mutating func visit(_ box: Box, depth: Int) throws -> Bool {
      switch box.type {
      case "mvhd", "tkhd", "mdhd":
        return try times(box)
      case "udta", "meta", "uuid":
        patches.append(.free(typeAt: box.start + 4, content: box.content..<box.end))
        return true
      case "free", "skip":
        patches.append(.zero(box.content..<box.end))
        return true
      case "dref":
        return try children(box, skipping: fullBoxAndCount, depth: depth)
      case "stsd":
        guard box.content + fullBoxAndCount <= box.end else { return false }
        var position = box.content + fullBoxAndCount
        while position < box.end {
          guard let entry = try self.box(at: position, limit: box.end, topLevel: false)
          else { return false }
          if audioSampleEntries.contains(entry.type) {
            guard try children(entry, skipping: audioSampleEntryFields, depth: depth + 1)
            else { return false }
          } else if visualSampleEntries.contains(entry.type) {
            guard try children(entry, skipping: visualSampleEntryFields, depth: depth + 1)
            else { return false }
          } else if forbidden.contains(entry.type) {
            guard try visit(entry, depth: depth + 1) else { return false }
          }
          position = entry.end
        }
        return true
      case _ where containers.contains(box.type):
        return try children(box, skipping: 0, depth: depth)
      default:
        return true
      }
    }

    /// The boxes of `box` after its first `skipping` content bytes.
    private mutating func children(_ box: Box, skipping: Int64, depth: Int) throws -> Bool {
      guard box.content + skipping <= box.end else { return false }
      return try boxes(from: box.content + skipping, to: box.end, depth: depth + 1, topLevel: false)
    }

    /// A full box that starts with its version and flags, then its creation and modification time.
    private mutating func times(_ box: Box) throws -> Bool {
      guard box.content + 4 <= box.end else { return false }
      try read(at: box.content, count: 1)
      let width: Int64
      switch header[0] {
      case 0: width = 4
      case 1: width = 8
      default: return false
      }
      let start = box.content + 4
      guard start + 2 * width <= box.end else { return false }
      patches.append(.zero(start..<start + 2 * width))
      return true
    }

    /// The box header at `position`, whose box must end by `limit`; nil for one that does not
    /// read. A size of zero runs to `limit`, at the top level only.
    private mutating func box(at position: Int64, limit: Int64, topLevel: Bool) throws -> Box? {
      guard limit - position >= 8 else { return nil }
      try read(at: position, count: 8)
      let type = String(decoding: header[4..<8], as: UTF8.self)
      let size32 = header[0..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
      let size: Int64
      let headerSize: Int64
      switch size32 {
      case 1:
        guard limit - position >= 16 else { return nil }
        try read(at: position + 8, count: 8)
        size = Int64(bitPattern: header[0..<8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        headerSize = 16
      case 0:
        guard topLevel else { return nil }
        size = limit - position
        headerSize = 8
      default:
        size = Int64(size32)
        headerSize = 8
      }
      guard size >= headerSize, size <= limit - position else { return nil }
      return Box(type: type, start: position, content: position + headerSize, end: position + size)
    }

    private mutating func read(at position: Int64, count: Int) throws {
      try header.withUnsafeMutableBytes { bytes in
        try file.read(at: position, into: UnsafeMutableRawBufferPointer(rebasing: bytes[..<count]))
      }
    }
  }

  private struct Box {
    let type: String
    let start: Int64
    let content: Int64
    let end: Int64
  }

  /// Writes zero bytes over `range` of `file`, in pieces.
  private static func zero(_ file: MediaFile, _ range: Range<Int64>) throws {
    let zeros = [UInt8](repeating: 0, count: zeroChunk)
    var position = range.lowerBound
    while position < range.upperBound {
      let count = Int(min(Int64(zeroChunk), range.upperBound - position))
      try zeros.withUnsafeBytes { buffer in
        try file.write(at: position, UnsafeRawBufferPointer(rebasing: buffer[..<count]))
      }
      position += Int64(count)
    }
  }

  private static let zeroChunk = 16 * 1_024

  /// A full box's version and flags, then a 32-bit entry count: `dref` and `stsd`.
  private static let fullBoxAndCount: Int64 = 8

  /// The sample entry's 8 bytes, then version 0 of the audio fields (ISO/IEC 14496-12 §12.2.3).
  private static let audioSampleEntryFields: Int64 = 28

  /// The sample entry's 8 bytes, then the visual fields (ISO/IEC 14496-12 §12.1.3).
  private static let visualSampleEntryFields: Int64 = 78

  private static let forbidden: Set<String> = ["udta", "meta", "uuid"]

  /// The containers the guard's walk descends into, the movie, track and media boxes included.
  private static let containers: Set<String> = [
    "moov", "trak", "mdia", "minf", "dinf", "stbl", "edts", "mvex", "moof", "traf", "mfra", "tref",
  ]

  private static let audioSampleEntries: Set<String> = ["mp4a"]

  private static let visualSampleEntries: Set<String> = [
    "avc1", "avc3", "hvc1", "hev1", "av01", "vp09", "mp4v",
  ]
}
