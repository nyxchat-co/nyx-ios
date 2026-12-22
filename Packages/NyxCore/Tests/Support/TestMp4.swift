import Foundation

/// MP4 files built and read in the tests, box by box, independently of `ContainerMetadataGuard`:
/// each case carries exactly the box, version or time it names, and a file a muxer wrote can be
/// read, patched or extended without the code under test.
///
/// The port of nyx-android's test `data/attachments/media/TestMp4.kt`, byte for byte, for the
/// tests of NyxCore and NyxKit. A box type is written in US-ASCII, as Kotlin's
/// `toByteArray(Charsets.US_ASCII)` writes it, so `©mod` is the type `?mod`. The sample entries
/// `avc1(…)` and `mp4a(…)` are split out of `videoTrak` and `audioTrak` for `TestRecordings`.
public enum TestMp4 {
  /// The boxes `boxes` descends into, with the bytes of their own fields before the first child.
  private static let containers: [String: Int] = [
    "moov": 0, "trak": 0, "mdia": 0, "minf": 0, "dinf": 0, "stbl": 0, "edts": 0,
    "udta": 0, "meta": 4, "dref": 8, "stsd": 8, "mp4a": 28, "avc1": 78,
  ]

  // MARK: - Building

  /// A box of `type` holding `payload`: a 32-bit size, the type, then the payload.
  public static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
    int(8 + payload.count) + usAscii(type) + payload
  }

  /// A container of `type` holding `children` in order.
  public static func container(_ type: String, _ children: [UInt8]...) -> [UInt8] {
    box(type, children.flatMap { $0 })
  }

  /// A full box: `version`, 24 bits of `flags`, then `fields`.
  public static func fullBox(_ type: String, _ version: Int, _ fields: [UInt8], flags: Int = 0)
    -> [UInt8]
  {
    box(
      type,
      [
        UInt8(truncatingIfNeeded: version), UInt8(truncatingIfNeeded: flags >> 16),
        UInt8(truncatingIfNeeded: flags >> 8), UInt8(truncatingIfNeeded: flags),
      ] + fields)
  }

  public static func ftyp() -> [UInt8] {
    box("ftyp", Array("isom".utf8) + int(0x200) + Array("isommp41".utf8))
  }

  /// Version 0 writes the times in 32 bits, version 1 in 64.
  public static func mvhd(version: Int = 0, creation: Int64 = 0, modification: Int64 = 0) -> [UInt8]
  {
    fullBox(
      "mvhd", version,
      times(version, creation, modification) + int(1_000) + duration(version, 5_000)
        + [UInt8](repeating: 0, count: 80))
  }

  public static func tkhd(
    version: Int = 0,
    creation: Int64 = 0,
    modification: Int64 = 0,
    trackId: Int = 1
  ) -> [UInt8] {
    fullBox(
      "tkhd", version,
      times(version, creation, modification) + int(trackId) + int(0) + duration(version, 5_000)
        + [UInt8](repeating: 0, count: 60),
      flags: 3)
  }

  public static func mdhd(version: Int = 0, creation: Int64 = 0, modification: Int64 = 0) -> [UInt8]
  {
    fullBox(
      "mdhd", version,
      times(version, creation, modification) + int(16_000) + duration(version, 80_000)
        + [UInt8](repeating: 0, count: 4))
  }

  /// An audio track as the muxer writes one: tkhd, then mdia with mdhd, hdlr and minf down to an
  /// `mp4a` sample entry.
  public static func audioTrak(
    version: Int = 0,
    tkhd: [UInt8]? = nil,
    mdhd: [UInt8]? = nil,
    sampleEntryExtra: [UInt8] = []
  ) -> [UInt8] {
    container(
      "trak",
      tkhd ?? TestMp4.tkhd(version: version),
      container(
        "mdia",
        mdhd ?? TestMp4.mdhd(version: version),
        fullBox("hdlr", 0, int(0) + Array("soun".utf8) + zeros(12) + Array("SoundHandle\0".utf8)),
        container(
          "minf",
          fullBox("smhd", 0, zeros(4)),
          container("dinf", fullBox("dref", 0, int(1) + fullBox("url ", 0, [], flags: 1))),
          container(
            "stbl",
            fullBox("stsd", 0, int(1) + mp4a(extra: sampleEntryExtra)),
            fullBox("stts", 0, int(1) + int(4) + int(1_024)),
            fullBox("stsc", 0, int(1) + int(1) + int(4) + int(1)),
            fullBox("stsz", 0, int(0) + int(4) + int(16) + int(16) + int(16) + int(16)),
            fullBox("stco", 0, int(1) + int(0))
          )
        )
      )
    )
  }

  /// The `mp4a` sample entry of `audioTrak`: version 0 of the sound description, its esds, then
  /// `extra`.
  public static func mp4a(extra: [UInt8] = []) -> [UInt8] {
    box(
      "mp4a",
      zeros(6) + short(1) + zeros(8) + short(1) + short(16) + zeros(4) + int(16_000 << 16)
        + fullBox("esds", 0, zeros(27)) + extra)
  }

  /// A video track as the muxer writes one: tkhd, then mdia with mdhd, hdlr and minf down to an
  /// `avc1` sample entry of `width` x `height` holding its avcC, a pasp and `sampleEntryExtra`.
  public static func videoTrak(
    version: Int = 0,
    tkhd: [UInt8]? = nil,
    mdhd: [UInt8]? = nil,
    width: Int = 1_280,
    height: Int = 720,
    sampleEntryExtra: [UInt8] = []
  ) -> [UInt8] {
    container(
      "trak",
      tkhd ?? TestMp4.tkhd(version: version, trackId: 1),
      container(
        "mdia",
        mdhd ?? TestMp4.mdhd(version: version),
        fullBox("hdlr", 0, int(0) + Array("vide".utf8) + zeros(12) + Array("VideoHandle\0".utf8)),
        container(
          "minf",
          fullBox("vmhd", 0, zeros(8), flags: 1),
          container("dinf", fullBox("dref", 0, int(1) + fullBox("url ", 0, [], flags: 1))),
          container(
            "stbl",
            fullBox(
              "stsd", 0, int(1) + avc1(width: width, height: height, extra: sampleEntryExtra)),
            fullBox("stts", 0, int(1) + int(4) + int(3_000)),
            fullBox("stss", 0, int(1) + int(1)),
            fullBox("stsc", 0, int(1) + int(1) + int(4) + int(1)),
            fullBox("stsz", 0, int(0) + int(4) + int(32) + int(32) + int(32) + int(32)),
            fullBox("stco", 0, int(1) + int(0))
          )
        )
      )
    )
  }

  /// The `avc1` sample entry of `videoTrak`: the visual fields, an avcC, a pasp, then `extra`.
  public static func avc1(width: Int = 1_280, height: Int = 720, extra: [UInt8] = []) -> [UInt8] {
    let avcC: [UInt8] =
      [1, 0x42, 0xC0, 0x1F, 0xFF, 0xE1] + short(4) + [0x67, 0x42, 0xC0, 0x1F] + [1] + short(2)
      + [0x68, 0xCE]
    return box(
      "avc1",
      zeros(6) + short(1) + zeros(16) + short(width) + short(height) + int(0x0048_0000)
        + int(0x0048_0000) + int(0) + short(1) + zeros(32) + short(0x18) + short(-1)
        + box("avcC", avcC) + box("pasp", int(1) + int(1)) + extra)
  }

  /// ftyp, moov with mvhd and `traks`, then an mdat of `mdat`; every time zero unless given.
  public static func file(
    version: Int = 0,
    mvhd: [UInt8]? = nil,
    traks: [[UInt8]]? = nil,
    mdat: [UInt8] = [UInt8](repeating: 7, count: 64)
  ) -> [UInt8] {
    let movie = [mvhd ?? TestMp4.mvhd(version: version)] + (traks ?? [audioTrak(version: version)])
    return ftyp() + box("moov", movie.flatMap { $0 }) + box("mdat", mdat)
  }

  /// A video as the transcoder's muxer lays it out with the streamable layout on: ftyp, moov with
  /// a video and an audio track, the rest of the space kept for the moov as a zeroed `free` box,
  /// then an mdat of `mdat` with a 64-bit size. Every time zero unless given.
  public static func streamableVideo(
    mvhd: [UInt8]? = nil,
    traks: [[UInt8]]? = nil,
    free: Int = 400,
    mdat: [UInt8] = [UInt8](repeating: 5, count: 256)
  ) -> [UInt8] {
    let movie =
      [mvhd ?? TestMp4.mvhd()] + (traks ?? [videoTrak(), audioTrak(tkhd: tkhd(trackId: 2))])
    return ftyp() + box("moov", movie.flatMap { $0 }) + box("free", zeros(free)) + largeMdat(mdat)
  }

  /// An mdat of `payload` with a 64-bit size: a 32-bit size of 1, the type, then the size.
  public static func largeMdat(_ payload: [UInt8]) -> [UInt8] {
    int(1) + Array("mdat".utf8) + long(Int64(16 + payload.count)) + payload
  }

  // MARK: - Reading

  /// One box of a file: its path from the top (`moov/trak/tkhd`), where it starts and how long it
  /// is.
  public struct Box: Equatable, Sendable {
    public let path: String
    public let offset: Int
    public let size: Int64
    public let headerSize: Int

    public var type: String { String(path.split(separator: "/").last ?? "") }
  }

  /// Every box of `bytes`, parents before their children, descending into the containers a muxer
  /// writes.
  public static func boxes(_ bytes: [UInt8]) -> [Box] {
    var out: [Box] = []
    walk(bytes, 0, bytes.count, "", &out)
    return out
  }

  /// The types of the top-level boxes of `bytes`, in order.
  public static func topLevel(_ bytes: [UInt8]) -> [String] {
    boxes(bytes).filter { !$0.path.contains("/") }.map(\.type)
  }

  /// Each track's samples, in file order, read where its tables put them: the chunk offsets of its
  /// `stco` or `co64`, the samples per chunk of its `stsc` and the sizes of its `stsz`, as a
  /// player's extractor reads them.
  public static func samples(_ bytes: [UInt8]) -> [[[UInt8]]] {
    let all = boxes(bytes)
    return all.filter { $0.path == "moov/trak" }.map { trak in
      let inTrak = all.filter {
        $0.path.hasPrefix("moov/trak/") && $0.offset > trak.offset
          && $0.offset < trak.offset + Int(trak.size)
      }
      func content(_ type: String) -> Int {
        let found = inTrak.filter { $0.type == type }
        precondition(found.count == 1, "\(found.count) \(type) boxes in a track")
        return found[0].offset + found[0].headerSize
      }
      let chunks: [Int64]
      let stcos = inTrak.filter { $0.type == "stco" }
      if stcos.count == 1 {
        let at = stcos[0].offset + stcos[0].headerSize
        chunks = (0..<Int(uint32(bytes, at + 4))).map { Int64(uint32(bytes, at + 8 + 4 * $0)) }
      } else {
        let at = content("co64")
        chunks = (0..<Int(uint32(bytes, at + 4))).map { int64(bytes, at + 8 + 8 * $0) }
      }
      // First chunk (from 1) and samples per chunk of each run of chunks
      let stsc = content("stsc")
      let runs = (0..<Int(uint32(bytes, stsc + 4))).map {
        (
          first: Int(uint32(bytes, stsc + 8 + 12 * $0)),
          count: Int(uint32(bytes, stsc + 12 + 12 * $0))
        )
      }
      let stsz = content("stsz")
      let fixed = Int(uint32(bytes, stsz + 4))
      let sizes = (0..<Int(uint32(bytes, stsz + 8))).map {
        fixed != 0 ? fixed : Int(uint32(bytes, stsz + 12 + 4 * $0))
      }
      var samples: [[UInt8]] = []
      samples.reserveCapacity(sizes.count)
      for (index, offset) in chunks.enumerated() {
        var at = Int(offset)
        guard let run = runs.last(where: { $0.first <= index + 1 }) else {
          preconditionFailure("no stsc run for chunk \(index + 1)")
        }
        for _ in 0..<run.count {
          let size = sizes[samples.count]
          samples.append(Array(bytes[at..<at + size]))
          at += size
        }
      }
      precondition(
        samples.count == sizes.count,
        "\(samples.count) samples in the chunks, \(sizes.count) in stsz")
      return samples
    }
  }

  /// The creation and modification time of each `type` box of `bytes`, in file order, as
  /// `[creation, modification]`: 32 bits each in version 0, 64 in version 1.
  public static func times(_ bytes: [UInt8], _ type: String) -> [[Int64]] {
    boxes(bytes).filter { $0.type == type }.map { box in
      let at = box.offset + box.headerSize
      return bytes[at] == 1
        ? [int64(bytes, at + 4), int64(bytes, at + 12)]
        : [Int64(uint32(bytes, at + 4)), Int64(uint32(bytes, at + 8))]
    }
  }

  /// `bytes` with the creation time of the `index`th `type` box set to `creation`, in the width
  /// of its version: the low 32 bits in version 0.
  public static func withCreationTime(
    _ bytes: [UInt8], _ type: String, _ creation: Int64, index: Int = 0
  ) -> [UInt8] {
    patchTime(bytes, type, creation, index: index, modification: false)
  }

  /// `bytes` with the modification time of the `index`th `type` box set to `modification`.
  public static func withModificationTime(
    _ bytes: [UInt8], _ type: String, _ modification: Int64, index: Int = 0
  ) -> [UInt8] {
    patchTime(bytes, type, modification, index: index, modification: true)
  }

  private static func patchTime(
    _ bytes: [UInt8], _ type: String, _ value: Int64, index: Int, modification: Bool
  ) -> [UInt8] {
    let box = boxes(bytes).filter { $0.type == type }[index]
    let content = box.offset + box.headerSize
    let width = bytes[content] == 1 ? 8 : 4
    let at = content + 4 + (modification ? width : 0)
    var patched = bytes
    let written = width == 8 ? long(value) : int(Int(truncatingIfNeeded: value))
    patched.replaceSubrange(at..<at + width, with: written)
    return patched
  }

  /// `bytes` with `child` added as the last child of the first box at `path`, and the 32-bit
  /// sizes of that box and of each box around it grown to match.
  public static func insertInto(_ bytes: [UInt8], _ path: String, _ child: [UInt8]) -> [UInt8] {
    let all = boxes(bytes)
    guard let target = all.first(where: { $0.path == path }) else {
      preconditionFailure("no box at \(path)")
    }
    let at = target.offset + Int(target.size)
    var grown = Array(bytes[0..<at]) + child + Array(bytes[at...])
    for box in all where box.offset <= target.offset && target.offset < box.offset + Int(box.size) {
      precondition(box.headerSize == 8, "a box with a 64-bit size around the insertion")
      grown.replaceSubrange(box.offset..<box.offset + 4, with: int(Int(box.size) + child.count))
    }
    return grown
  }

  private static func walk(
    _ bytes: [UInt8],
    _ from: Int,
    _ to: Int,
    _ parent: String,
    _ out: inout [Box]
  ) {
    var position = from
    while position + 8 <= to {
      let size32 = uint32(bytes, position)
      let type = latin1(bytes[position + 4..<position + 8])
      let size: Int64
      let header: Int
      switch size32 {
      case 1:
        size = int64(bytes, position + 8)
        header = 16
      case 0:
        size = Int64(to - position)
        header = 8
      default:
        size = Int64(size32)
        header = 8
      }
      // A size shorter than its header ends the walk, where Kotlin's would read past the array.
      guard size >= Int64(header) else { return }
      let path = parent.isEmpty ? type : "\(parent)/\(type)"
      out.append(Box(path: path, offset: position, size: size, headerSize: header))
      if let fields = containers[type] {
        walk(bytes, position + header + fields, position + Int(size), path, &out)
      }
      position += Int(size)
    }
  }

  public static func concat(_ parts: [UInt8]...) -> [UInt8] {
    parts.flatMap { $0 }
  }

  private static func times(_ version: Int, _ creation: Int64, _ modification: Int64) -> [UInt8] {
    version == 1
      ? long(creation) + long(modification)
      : int(Int(truncatingIfNeeded: creation)) + int(Int(truncatingIfNeeded: modification))
  }

  private static func duration(_ version: Int, _ value: Int64) -> [UInt8] {
    version == 1 ? long(value) : int(Int(value))
  }

  /// The low 32 bits of `value`, big-endian: `ByteBuffer.putInt`.
  public static func int(_ value: Int) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
  }

  public static func long(_ value: Int64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) }
  }

  public static func short(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
  }

  public static func zeros(_ count: Int) -> [UInt8] {
    [UInt8](repeating: 0, count: count)
  }

  /// `type` in US-ASCII, with `?` for anything else.
  public static func usAscii(_ type: String) -> [UInt8] {
    type.unicodeScalars.map { $0.isASCII ? UInt8($0.value) : UInt8(ascii: "?") }
  }

  /// One character a byte, as Kotlin's `Charsets.ISO_8859_1` reads them.
  public static func latin1(_ bytes: ArraySlice<UInt8>) -> String {
    String(String.UnicodeScalarView(bytes.map(Unicode.Scalar.init)))
  }

  public static func uint32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    bytes[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
  }

  public static func int64(_ bytes: [UInt8], _ at: Int) -> Int64 {
    Int64(bitPattern: bytes[at..<at + 8].reduce(0) { $0 << 8 | UInt64($1) })
  }
}
