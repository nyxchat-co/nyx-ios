import Foundation

/// Puts the moov of an MP4 the transcoder wrote ahead of its samples, in place
/// (`docs/protocols/attachments.md`, "On the device": a receiver plays a video while it downloads
/// only when the moov, the index of every sample, comes first): nyx-android's
/// `data/attachments/media/Mp4MoovFirst.kt`.
///
/// Android's transcoder muxer reserves 400 000 bytes after the ftyp for the moov and writes it
/// there while it fits. Its sample tables grow with every sample: 4 bytes a frame in `stsz`, about
/// 8 more in `stts` when a camera's timestamps are uneven, 4 an AAC frame. The moov of a long
/// video, or of a 60 fps one, outgrows the reserve; Media3 then leaves the reserve as a zeroed
/// `free` box and writes the moov after the mdat. `moveMoovFirst` turns that file, ftyp, `free` or
/// `skip` boxes, mdat, moov, into ftyp, moov, mdat: the padding goes, the mdat moves by what the
/// moov takes beyond it, and every chunk offset in the moov (`stco`, `co64`) moves with it.
/// Nothing else of the file changes. A file whose moov already comes before its mdat is left as
/// it is.
///
/// The moov is read into memory, at most `maxMoovBytes`; the mdat is moved in pieces of
/// `moveChunkBytes`, with the caller's checkpoint run before each. While the mdat moves the file
/// is not a playable MP4: a move stopped there leaves it to the caller to delete, as a stopped
/// transcode's output is.
public enum Mp4MoovFirst {
  /// The largest moov this moves: a 15-minute 60 fps video's comes to about 1 MB.
  public static let maxMoovBytes: Int64 = 16 * 1_024 * 1_024

  /// How much of the mdat moves between two checkpoints.
  public static let moveChunkBytes = 1_024 * 1_024

  /// Whether the moov of the file at `url` comes before its mdat once this returns: moved there,
  /// or there already. False for a layout other than ftyp, padding, mdat, moov, or a moov whose
  /// chunk offsets do not all point into the mdat; such a file is left untouched. `checkpoint`
  /// runs before each piece of the mdat moves and throws to stop the move. The file is opened for
  /// reading and writing, and created empty when it is missing, as Android's `RandomAccessFile`
  /// opens it; an empty file is no MP4, so that answer is false.
  ///
  /// - Precondition: `chunkBytes` is positive.
  /// - Throws: what `checkpoint` throws, and an I/O failure.
  public static func moveMoovFirst(
    fileAt url: URL,
    checkpoint: () throws -> Void,
    chunkBytes: Int = moveChunkBytes
  ) throws -> Bool {
    precondition(chunkBytes > 0, "chunkBytes must be positive")
    return try move(MediaFile(updating: url), checkpoint: checkpoint, chunkBytes: chunkBytes)
  }

  /// A top-level box: its type, where it starts, where its content starts, and where it ends.
  private struct Box {
    let type: String
    let start: Int64
    let content: Int64
    let end: Int64

    var size: Int64 { end - start }
  }

  private static func move(
    _ file: MediaFile,
    checkpoint: () throws -> Void,
    chunkBytes: Int
  ) throws -> Bool {
    guard let boxes = try topLevel(file) else { return false }
    let moovs = boxes.indices.filter { boxes[$0].type == "moov" }
    let mdats = boxes.indices.filter { boxes[$0].type == "mdat" }
    guard moovs.count == 1, mdats.count == 1, boxes[0].type == "ftyp" else { return false }
    let moov = boxes[moovs[0]]
    let mdat = boxes[mdats[0]]
    if moov.start < mdat.start { return true }
    // As the muxer leaves a moov that outgrew its reserve: ftyp, the reserve, mdat, moov
    guard boxes.count >= 3, moovs[0] == boxes.count - 1, mdats[0] == boxes.count - 2 else {
      return false
    }
    guard boxes[1..<boxes.count - 2].allSatisfy({ padding.contains($0.type) }) else {
      return false
    }
    guard moov.size <= maxMoovBytes else { return false }

    let ftyp = boxes[0]
    let moved = ftyp.end + moov.size
    let delta = moved - mdat.start
    var bytes = [UInt8](repeating: 0, count: Int(moov.size))
    defer { bytes.wipe() }
    try file.read(at: moov.start, into: &bytes)
    guard shiftChunkOffsets(&bytes, delta: delta, samples: mdat.content...mdat.end) else {
      return false
    }
    try moveRange(
      file, from: mdat.start, to: moved, length: mdat.size, checkpoint: checkpoint,
      chunkBytes: chunkBytes)
    try bytes.withUnsafeBytes { try file.write(at: ftyp.end, $0) }
    try file.truncate(to: moved + mdat.size)
    return true
  }

  /// The top-level boxes of `file`, in order; nil when one runs past the end or is shorter than
  /// its header, and for an empty file.
  private static func topLevel(_ file: MediaFile) throws -> [Box]? {
    let length = try file.length()
    var header = [UInt8](repeating: 0, count: largeHeaderSize)
    var boxes: [Box] = []
    var position: Int64 = 0
    while position < length {
      if length - position < Int64(headerSize) { return nil }
      try header.withUnsafeMutableBytes { buffer in
        try file.read(at: position, into: UnsafeMutableRawBufferPointer(rebasing: buffer[..<8]))
      }
      let type = latin1(header[4..<8])
      let size: Int64
      let headerLength: Int
      switch bigEndian(header, 0, width: 4) {
      case largeSize:
        if length - position < Int64(largeHeaderSize) { return nil }
        try header.withUnsafeMutableBytes { buffer in
          try file.read(
            at: position + Int64(headerSize),
            into: UnsafeMutableRawBufferPointer(rebasing: buffer[8..<16]))
        }
        // A 64-bit size past Int64.max reads as negative, as it does in Android's Long
        size = Int64(bitPattern: bigEndian(header, headerSize, width: 8))
        headerLength = largeHeaderSize
      case toTheEnd:
        size = length - position
        headerLength = headerSize
      case let size32:
        size = Int64(size32)
        headerLength = headerSize
      }
      if size < Int64(headerLength) || size > length - position { return nil }
      boxes.append(
        Box(
          type: type, start: position, content: position + Int64(headerLength),
          end: position + size))
      position += size
    }
    return boxes.isEmpty ? nil : boxes
  }

  /// Adds `delta` to every chunk offset of `moov`, a whole moov box: one `stco` or `co64` in each
  /// track's `mdia/minf/stbl`. False, with `moov` partly patched, when a box runs past its parent,
  /// a track has no such table or two, or an offset is outside `samples` or would not fit its
  /// table.
  private static func shiftChunkOffsets(
    _ moov: inout [UInt8],
    delta: Int64,
    samples: ClosedRange<Int64>
  ) -> Bool {
    let header = bigEndian(moov, 0, width: 4) == largeSize ? largeHeaderSize : headerSize
    guard let tables = shiftUnder(&moov, from: header, to: moov.count, delta, samples) else {
      return false
    }
    return tables > 0
  }

  /// Shifts the chunk offsets of the boxes from `from` to `to`; how many tables it shifted, or
  /// nil for a malformed one.
  private static func shiftUnder(
    _ moov: inout [UInt8],
    from: Int,
    to: Int,
    _ delta: Int64,
    _ samples: ClosedRange<Int64>
  ) -> Int? {
    var tables = 0
    var position = from
    while position < to {
      if to - position < headerSize { return nil }
      let type = latin1(moov[position + 4..<position + 8])
      let size: Int64
      let headerLength: Int
      switch bigEndian(moov, position, width: 4) {
      case largeSize:
        if to - position < largeHeaderSize { return nil }
        size = Int64(bitPattern: bigEndian(moov, position + headerSize, width: 8))
        headerLength = largeHeaderSize
      case toTheEnd:
        return nil
      case let size32:
        size = Int64(size32)
        headerLength = headerSize
      }
      if size < Int64(headerLength) || size > Int64(to - position) { return nil }
      let end = position + Int(size)
      let content = position + headerLength
      switch type {
      case "trak":
        guard shiftUnder(&moov, from: content, to: end, delta, samples) == 1 else { return nil }
        tables += 1
      case _ where trackContainers.contains(type):
        guard let shifted = shiftUnder(&moov, from: content, to: end, delta, samples) else {
          return nil
        }
        tables += shifted
      case "stco":
        guard shiftEntries(&moov, content: content, end: end, width: 4, delta, samples) else {
          return nil
        }
        tables += 1
      case "co64":
        guard shiftEntries(&moov, content: content, end: end, width: 8, delta, samples) else {
          return nil
        }
        tables += 1
      default:
        break
      }
      position = end
    }
    return tables
  }

  /// The entries of an `stco` (`width` 4) or a `co64` (`width` 8) whose content runs from
  /// `content` to `end`, each moved by `delta`.
  private static func shiftEntries(
    _ moov: inout [UInt8],
    content: Int,
    end: Int,
    width: Int,
    _ delta: Int64,
    _ samples: ClosedRange<Int64>
  ) -> Bool {
    if end - content < fullBoxAndCount { return false }
    let count = Int64(bigEndian(moov, content + fullBoxFields, width: 4))
    if count * Int64(width) > Int64(end - content - fullBoxAndCount) { return false }
    for index in 0..<Int(count) {
      let at = content + fullBoxAndCount + index * width
      let offset =
        width == 4
        ? Int64(bigEndian(moov, at, width: 4)) : Int64(bitPattern: bigEndian(moov, at, width: 8))
      if !samples.contains(offset) { return false }
      let shifted = offset + delta
      if width == 4 && !(0...uint32Max).contains(shifted) { return false }
      put(&moov, at, UInt64(bitPattern: shifted), width: width)
    }
    return true
  }

  /// Copies the `length` bytes at `from` to `to` within `file`, the two ranges overlapping or
  /// not: from the end down when it moves them up, so no byte is overwritten before it is read.
  /// The buffer is zeroed after.
  private static func moveRange(
    _ file: MediaFile,
    from: Int64,
    to: Int64,
    length: Int64,
    checkpoint: () throws -> Void,
    chunkBytes: Int
  ) throws {
    if from == to { return }
    var buffer = [UInt8](repeating: 0, count: chunkBytes)
    defer { buffer.wipe() }
    var done: Int64 = 0
    while done < length {
      try checkpoint()
      let count = Int(min(Int64(chunkBytes), length - done))
      let offset = to > from ? length - done - Int64(count) : done
      try buffer.withUnsafeMutableBytes { bytes in
        let piece = UnsafeMutableRawBufferPointer(rebasing: bytes[..<count])
        try file.read(at: from + offset, into: piece)
        try file.write(at: to + offset, UnsafeRawBufferPointer(piece))
      }
      done += Int64(count)
    }
  }

  /// `width` big-endian bytes of `bytes` from `index`.
  private static func bigEndian(_ bytes: [UInt8], _ index: Int, width: Int) -> UInt64 {
    bytes[index..<index + width].reduce(0) { $0 << 8 | UInt64($1) }
  }

  /// Writes the low `width` bytes of `value`, big-endian, at `index`.
  private static func put(_ bytes: inout [UInt8], _ index: Int, _ value: UInt64, width: Int) {
    for byte in 0..<width {
      bytes[index + byte] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(width - 1 - byte)))
    }
  }

  /// One character a byte, as ISO 8859-1 reads them.
  private static func latin1(_ bytes: ArraySlice<UInt8>) -> String {
    var scalars = String.UnicodeScalarView()
    for byte in bytes { scalars.append(Unicode.Scalar(byte)) }
    return String(scalars)
  }

  private static let headerSize = 8
  private static let largeHeaderSize = 16
  private static let largeSize: UInt64 = 1
  private static let toTheEnd: UInt64 = 0
  private static let uint32Max: Int64 = 0xFFFF_FFFF

  /// A full box's version and flags.
  private static let fullBoxFields = 4

  /// A full box's version and flags, then a 32-bit entry count.
  private static let fullBoxAndCount = 8

  /// The boxes between a `trak` and its chunk offsets.
  private static let trackContainers: Set<String> = ["mdia", "minf", "stbl"]

  /// What may sit between the ftyp and the mdat: the emptied reserve.
  private static let padding: Set<String> = ["free", "skip"]
}
