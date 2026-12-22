/// What `Mp4Check` refused, named as `GuardResult.rejected(found:)` names it: nyx-android's
/// `Mp4Refusal`.
struct Mp4Refusal: Error {
  let found: String
}

/// One walk over the box tree of an MP4 the app produced, for `ContainerMetadataGuard.checkMp4`
/// (`docs/protocols/attachments.md`, "On the device"): nyx-android's `Mp4Check`
/// (`data/attachments/media/ContainerMetadataGuard.kt`).
/// - the file starts with `ftyp` and holds one `moov` and an `mdat`, in either order: a voice note
///   has its moov at the end, a video its moov first, in the streamable layout (ftyp, moov, the rest
///   of the moov's reserve as `free`, mdat) or, once `Mp4MoovFirst` moved a moov that outgrew the
///   reserve, ftyp, moov, mdat;
/// - a `free` or `skip` box, wherever it sits, holds zeros only;
/// - `moov` holds one mvhd and at least one `trak`; each `trak` holds one tkhd and one `mdia`, and
///   each `mdia` one mdhd;
/// - the creation and modification times of every mvhd, tkhd and mdhd are zero: 32 bits each in
///   version 0, 64 in version 1, and any other version is a rejection;
/// - no `udta`, `meta` or `uuid` (XMP) box sits anywhere. The walk descends into every container
///   of the movie, track, media and sample tables, into `dref`, `stsd` and the audio and video
///   sample entries; a sample entry of any other type is a rejection. Any other box is a leaf,
///   skipped by its size;
/// - a box shorter than its header, one that runs past its parent or the file, a size of zero
///   (to the end of the file) anywhere but the top level, a type that is not four printable
///   characters, and nesting deeper than `maxDepth` are rejections.
///
/// Only box headers, the times and the padding are read: the other leaves, `mdat` included, are
/// skipped by position.
final class Mp4Check {
  private let file: MediaFile
  private let length: Int64
  private var buffer = [UInt8](repeating: 0, count: Int(largeHeaderSize))

  /// A box at `start`: its type, where its content starts, and where it ends.
  private struct Box {
    let type: String
    let start: Int64
    let content: Int64
    let end: Int64
  }

  init(file: MediaFile) throws {
    self.file = file
    length = try file.length()
  }

  func run() throws -> GuardResult {
    if length == 0 { throw Mp4Refusal(found: "truncated") }
    var moov = false
    var mdat = false
    var position: Int64 = 0
    while position < length {
      let box = try box(at: position, limit: length, topLevel: true)
      if position == 0 && box.type != "ftyp" { throw Mp4Refusal(found: "no ftyp") }
      switch box.type {
      case "moov":
        if moov { throw Mp4Refusal(found: "second moov") }
        moov = true
      case "mdat":
        mdat = true
      default:
        break
      }
      try visit(box, depth: 0)
      position = box.end
    }
    if !moov { throw Mp4Refusal(found: "no moov") }
    if !mdat { throw Mp4Refusal(found: "no mdat") }
    return .clean
  }

  /// Checks `box` and, for a container, everything inside it.
  private func visit(_ box: Box, depth: Int) throws {
    if depth > Self.maxDepth { throw Mp4Refusal(found: "too deep") }
    if Self.forbidden.contains(box.type) { throw Mp4Refusal(found: box.type) }
    switch box.type {
    case "mvhd", "tkhd", "mdhd":
      try checkTimes(box)
    case _ where Self.padding.contains(box.type):
      try requireZeros(box)
    case "moov":
      let counts = try children(of: box, from: box.content, depth: depth)
      try requireOne(counts, "mvhd")
      if counts["trak"] == nil { throw Mp4Refusal(found: "no track") }
    case "trak":
      let counts = try children(of: box, from: box.content, depth: depth)
      try requireOne(counts, "tkhd")
      // An mdia that is missing has no mdhd either
      if counts["mdia"] == nil { throw Mp4Refusal(found: "no mdhd") }
      try requireOne(counts, "mdia")
    case "mdia":
      try requireOne(children(of: box, from: box.content, depth: depth), "mdhd")
    case "dref":
      _ = try children(of: box, from: box.content + Self.fullBoxAndCount, depth: depth)
    case "stsd":
      try sampleEntries(box, depth: depth)
    case _ where Self.containers.contains(box.type):
      _ = try children(of: box, from: box.content, depth: depth)
    default:
      break
    }
  }

  /// Each box from `from` to the end of `parent`, visited; how many of each type there were.
  private func children(of parent: Box, from: Int64, depth: Int) throws -> [String: Int] {
    if from > parent.end { throw Mp4Refusal(found: "malformed box") }
    var counts: [String: Int] = [:]
    var position = from
    while position < parent.end {
      let child = try box(at: position, limit: parent.end, topLevel: false)
      counts[child.type, default: 0] += 1
      try visit(child, depth: depth + 1)
      position = child.end
    }
    return counts
  }

  /// The sample entries of an `stsd`: each one an audio or a video entry, whose own boxes follow
  /// its fixed fields.
  private func sampleEntries(_ stsd: Box, depth: Int) throws {
    if stsd.content + Self.fullBoxAndCount > stsd.end { throw Mp4Refusal(found: "malformed box") }
    var position = stsd.content + Self.fullBoxAndCount
    while position < stsd.end {
      let entry = try box(at: position, limit: stsd.end, topLevel: false)
      if Self.forbidden.contains(entry.type) { throw Mp4Refusal(found: entry.type) }
      let fields: Int64
      if Self.audioSampleEntries.contains(entry.type) {
        // Version 0 of the sound description; versions 1 and 2 add fields of their own
        if try entry.content + Self.audioSampleEntryFields > entry.end
          || readUnsigned(at: entry.content + Self.audioVersionOffset, width: 2) != 0
        {
          throw Mp4Refusal(found: "sample entry")
        }
        fields = Self.audioSampleEntryFields
      } else if Self.visualSampleEntries.contains(entry.type) {
        fields = Self.visualSampleEntryFields
      } else {
        throw Mp4Refusal(found: "sample entry")
      }
      _ = try children(of: entry, from: entry.content + fields, depth: depth + 1)
      position = entry.end
    }
  }

  private func requireOne(_ counts: [String: Int], _ type: String) throws {
    switch counts[type] {
    case nil: throw Mp4Refusal(found: "no \(type)")
    case 1: break
    default: throw Mp4Refusal(found: "second \(type)")
    }
  }

  /// mvhd, tkhd and mdhd start alike: version, flags, then the creation and the modification time.
  private func checkTimes(_ box: Box) throws {
    if box.content + Self.fullBoxFields > box.end { throw Mp4Refusal(found: "malformed box") }
    let width: Int
    switch try readUnsigned(at: box.content, width: 1) {
    case 0: width = 4
    case 1: width = 8
    default: throw Mp4Refusal(found: "\(box.type) version")
    }
    if box.content + Self.fullBoxFields + 2 * Int64(width) > box.end {
      throw Mp4Refusal(found: "malformed box")
    }
    let creation = try readUnsigned(at: box.content + Self.fullBoxFields, width: width)
    let modification = try readUnsigned(
      at: box.content + Self.fullBoxFields + Int64(width), width: width)
    if creation != 0 || modification != 0 { throw Mp4Refusal(found: "\(box.type) time") }
  }

  /// A `free` or `skip` box holds zeros only: the space the streamable layout keeps for the moov
  /// comes zeroed, so anything in it, an earlier moov with the clock in it included, is a rejection.
  private func requireZeros(_ box: Box) throws {
    var chunk = [UInt8](repeating: 0, count: Self.zeroCheckChunk)
    var position = box.content
    while position < box.end {
      let count = Int(min(Int64(chunk.count), box.end - position))
      try chunk.withUnsafeMutableBytes { buffer in
        try file.read(at: position, into: UnsafeMutableRawBufferPointer(rebasing: buffer[..<count]))
      }
      if chunk[..<count].contains(where: { $0 != 0 }) { throw Mp4Refusal(found: box.type) }
      position += Int64(count)
    }
  }

  /// The box header at `position`, whose box must end by `limit`: a 32-bit size and the type, then
  /// a 64-bit size when the first is 1. A size of 0 runs to `limit`, at the top level only.
  private func box(at position: Int64, limit: Int64, topLevel: Bool) throws -> Box {
    if limit - position < Self.headerSize { throw overrun(limit) }
    try read(at: position, count: Int(Self.headerSize))
    if !buffer[4..<Int(Self.headerSize)].allSatisfy(Self.isTypeCharacter) {
      throw Mp4Refusal(found: "malformed box")
    }
    let type = latin1(buffer[4..<Int(Self.headerSize)])
    let size: Int64
    let headerSize: Int64
    switch unsigned(count: 4) {
    case Self.largeSize:
      if limit - position < Self.largeHeaderSize { throw overrun(limit) }
      try read(at: position + Self.headerSize, count: Int(Self.largeHeaderSize - Self.headerSize))
      // A 64-bit size past Int64.max reads as negative, as it does in Android's Long
      size = Int64(bitPattern: unsigned(count: 8))
      headerSize = Self.largeHeaderSize
    case Self.toTheEnd:
      if !topLevel { throw Mp4Refusal(found: "malformed box") }
      size = limit - position
      headerSize = Self.headerSize
    case let size32:
      size = Int64(size32)
      headerSize = Self.headerSize
    }
    if size < headerSize { throw Mp4Refusal(found: "malformed box") }
    if size > limit - position { throw overrun(limit) }
    return Box(type: type, start: position, content: position + headerSize, end: position + size)
  }

  /// A box that runs past `limit`: past the end of the file, or past its parent's.
  private func overrun(_ limit: Int64) -> Mp4Refusal {
    Mp4Refusal(found: limit == length ? "truncated" : "malformed box")
  }

  private func read(at position: Int64, count: Int) throws {
    try buffer.withUnsafeMutableBytes { bytes in
      try file.read(at: position, into: UnsafeMutableRawBufferPointer(rebasing: bytes[..<count]))
    }
  }

  /// `width` big-endian bytes at `position` of the file.
  private func readUnsigned(at position: Int64, width: Int) throws -> UInt64 {
    try read(at: position, count: width)
    return unsigned(count: width)
  }

  /// The first `count` bytes of `buffer`, big-endian.
  private func unsigned(count: Int) -> UInt64 {
    buffer[..<count].reduce(0) { $0 << 8 | UInt64($1) }
  }

  /// One character a byte, as ISO 8859-1 reads them.
  private func latin1(_ bytes: ArraySlice<UInt8>) -> String {
    var scalars = String.UnicodeScalarView()
    for byte in bytes { scalars.append(Unicode.Scalar(byte)) }
    return String(scalars)
  }

  /// Printable ASCII, and the © that QuickTime's own tags start with.
  private static func isTypeCharacter(_ byte: UInt8) -> Bool {
    (0x20...0x7E).contains(byte) || byte == 0xA9
  }

  private static let headerSize: Int64 = 8
  private static let largeHeaderSize: Int64 = 16
  private static let largeSize: UInt64 = 1
  private static let toTheEnd: UInt64 = 0

  /// A full box's version and flags.
  private static let fullBoxFields: Int64 = 4

  /// A full box's version and flags, then a 32-bit entry count: `dref` and `stsd`.
  private static let fullBoxAndCount: Int64 = 8

  /// The sample entry's 8 bytes, then version 0 of the audio fields (ISO/IEC 14496-12 §12.2.3).
  private static let audioSampleEntryFields: Int64 = 28

  /// Where the sound description's version sits, after the sample entry's 8 bytes.
  private static let audioVersionOffset: Int64 = 8

  /// The sample entry's 8 bytes, then the visual fields (ISO/IEC 14496-12 §12.1.3).
  private static let visualSampleEntryFields: Int64 = 78

  static let maxDepth = 16

  /// User data, metadata, and the extended-type box Media3 writes XMP into.
  private static let forbidden: Set<String> = ["udta", "meta", "uuid"]

  /// Space that holds nothing; `requireZeros` reads it in pieces of `zeroCheckChunk`.
  private static let padding: Set<String> = ["free", "skip"]

  private static let zeroCheckChunk = 16 * 1_024

  /// Containers whose children follow their header at once.
  private static let containers: Set<String> = [
    "minf", "dinf", "stbl", "edts", "mvex", "moof", "traf", "mfra", "tref",
  ]

  /// AAC, which voice notes and video carry.
  private static let audioSampleEntries: Set<String> = ["mp4a"]

  /// H.264, which video is transcoded to, and the other codecs Media3's muxer writes into MP4.
  private static let visualSampleEntries: Set<String> = [
    "avc1", "avc3", "hvc1", "hev1", "av01", "vp09", "mp4v",
  ]
}
