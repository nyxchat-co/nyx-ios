import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `Mp4MoovFirstTest` (`docs/protocols/attachments.md`, "On the device":
/// a video plays while it downloads only with its moov ahead of its samples), on files in the
/// layouts Media3's own muxers write (`TestRecordings`): the transcoder's, whose 400 000-byte moov
/// reserve a long video's sample tables outgrow, and the plain `Mp4Muxer` with its moov at the end.
/// Every sample is read back where the moved moov says it is (`TestMp4.samples`), and the guard
/// still passes the file.
struct Mp4MoovFirstTests {
  private let folder: TemporaryFolder

  init() throws {
    folder = try TemporaryFolder("Mp4MoovFirstTests")
  }

  private struct Stopped: Error, Equatable {
    let message: String
  }

  @Test(
    "should move the moov of a 15-minute 60 fps video ahead of its samples, every sample where the moov says"
  )
  func movesTheMoovOfALongVideo() throws {
    // Given - the transcoder's muxer fed the longest video it takes, at a phone camera's 60 fps
    let file = try TestRecordings.muxStreamable(newFile(), seconds: 900, fps: 60)
    let written = try TemporaryFolder.bytes(file)
    // ...whose moov outgrew Media3's reserve, so that Media3 wrote it after the samples
    #expect(TestMp4.topLevel(written) == ["ftyp", "free", "mdat", "moov"])
    #expect(try top(written, "moov").size > 400_000)
    let before = TestMp4.samples(written)
    #expect(before.map(\.count) == [54_000, TestRecordings.audioFrames(seconds: 900, fps: 60)])

    // When
    let moovFirst = try Mp4MoovFirst.moveMoovFirst(fileAt: file, checkpoint: {})

    // Then - ftyp, moov, mdat, the reserve gone
    #expect(moovFirst)
    let rewritten = try TemporaryFolder.bytes(file)
    #expect(TestMp4.topLevel(rewritten) == ["ftyp", "moov", "mdat"])
    #expect(Int64(written.count) - (try top(written, "free").size) == Int64(rewritten.count))
    // ...every sample read where the moved moov puts it, and the rest of the moov as it was
    try expectSameSamples(before, TestMp4.samples(rewritten))
    #expect(try content(written, "mdat") == content(rewritten, "mdat"))
    #expect(try moovWithoutChunkOffsets(written) == moovWithoutChunkOffsets(rewritten))
    // ...and the guard passes it
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .clean)
  }

  @Test("should leave a moov that fits its reserve where it is")
  func leavesAMoovInItsReserve() throws {
    // Given - ten seconds, whose moov the transcoder's muxer writes ahead of the samples
    let file = try TestRecordings.muxStreamable(newFile(), seconds: 10, fps: 30)
    let written = try TemporaryFolder.bytes(file)
    #expect(TestMp4.topLevel(written) == ["ftyp", "moov", "free", "mdat"])

    // When
    let moovFirst = try Mp4MoovFirst.moveMoovFirst(
      fileAt: file, checkpoint: { throw Stopped(message: "nothing to move") })

    // Then
    #expect(moovFirst)
    #expect(try TemporaryFolder.bytes(file) == written)
  }

  @Test(
    "should move a moov written after the samples with nothing between the ftyp and the mdat")
  func movesAMoovWithNothingBeforeTheMdat() throws {
    // Given - ftyp, mdat, moov: the samples move up by the whole moov, less than their own
    // length, so that the old and the new place overlap across many pieces
    let file = try TestRecordings.muxMoovLast(newFile(), seconds: 20, fps: 30, frameBytes: 64)
    let written = try TemporaryFolder.bytes(file)
    #expect(TestMp4.topLevel(written) == ["ftyp", "mdat", "moov"])
    #expect(try top(written, "moov").size < top(written, "mdat").size - 4 * 4_096)
    let before = TestMp4.samples(written)

    // When
    #expect(try Mp4MoovFirst.moveMoovFirst(fileAt: file, checkpoint: {}, chunkBytes: 4_096))

    // Then
    let rewritten = try TemporaryFolder.bytes(file)
    #expect(TestMp4.topLevel(rewritten) == ["ftyp", "moov", "mdat"])
    #expect(rewritten.count == written.count)
    try expectSameSamples(before, TestMp4.samples(rewritten))
    #expect(try moovWithoutChunkOffsets(written) == moovWithoutChunkOffsets(rewritten))
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .clean)
  }

  @Test(
    "should move the samples down when the padding ahead of them is larger than the moov")
  func movesTheSamplesDown() throws {
    // Given - ftyp, 200 000 bytes of free, mdat, a moov of a few kilobytes: the samples move
    // down by less than their own length, so that the old and the new place overlap
    let file = try TestRecordings.muxMoovLast(
      newFile(), seconds: 20, fps: 30, freeAfterFtyp: 200_000, frameBytes: 512)
    let written = try TemporaryFolder.bytes(file)
    #expect(TestMp4.topLevel(written) == ["ftyp", "free", "mdat", "moov"])
    let down = try top(written, "free").size - top(written, "moov").size
    #expect(try (1..<top(written, "mdat").size - 4 * 4_096).contains(down))
    let before = TestMp4.samples(written)

    // When
    #expect(try Mp4MoovFirst.moveMoovFirst(fileAt: file, checkpoint: {}, chunkBytes: 4_096))

    // Then
    let rewritten = try TemporaryFolder.bytes(file)
    #expect(TestMp4.topLevel(rewritten) == ["ftyp", "moov", "mdat"])
    #expect(Int64(written.count) - (try top(written, "free").size) == Int64(rewritten.count))
    try expectSameSamples(before, TestMp4.samples(rewritten))
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .clean)
  }

  @Test(
    "should run the checkpoint before each piece of the samples it moves, and stop when it throws")
  func runsTheCheckpointBeforeEachPiece() throws {
    // Given
    let file = try TestRecordings.muxMoovLast(newFile(), seconds: 20, fps: 30)
    let pieces = (try top(TemporaryFolder.bytes(file), "mdat").size + 4_095) / 4_096
    var checks = 0

    // When - every piece moved
    #expect(
      try Mp4MoovFirst.moveMoovFirst(fileAt: file, checkpoint: { checks += 1 }, chunkBytes: 4_096))

    // Then
    #expect(Int64(checks) == pieces)

    // Given / When - the third checkpoint stops the move
    let stopped = try TestRecordings.muxMoovLast(newFile(), seconds: 20, fps: 30)
    checks = 0
    let thrown = #expect(throws: Stopped.self) {
      try Mp4MoovFirst.moveMoovFirst(
        fileAt: stopped,
        checkpoint: {
          checks += 1
          if checks == 3 { throw Stopped(message: "Session not usable") }
        },
        chunkBytes: 4_096)
    }

    // Then - its error goes on, and nothing more is moved
    #expect(thrown?.message == "Session not usable")
    #expect(checks == 3)
  }

  @Test("should refuse a layout the muxer does not write, and leave the file as it was")
  func refusesOtherLayouts() throws {
    let base = try TemporaryFolder.bytes(
      TestRecordings.muxMoovLast(newFile(), seconds: 2, fps: 30))
    let mdat = try top(base, "mdat")
    let moov = try top(base, "moov")
    let ftypEnd = Int(try top(base, "ftyp").size)
    let cases: [(String, [UInt8])] = [
      ("a box after the moov", TestMp4.concat(base, TestMp4.box("free", TestMp4.zeros(16)))),
      (
        "two mdats",
        TestMp4.concat(
          Array(base[0..<moov.offset]), TestMp4.box("mdat", TestMp4.zeros(16)),
          Array(base[moov.offset...]))
      ),
      (
        "a box other than padding before the mdat",
        TestMp4.concat(
          Array(base[0..<ftypEnd]), TestMp4.box("uuid", TestMp4.zeros(16)), Array(base[ftypEnd...]))
      ),
      ("no ftyp first", TestMp4.concat(TestMp4.box("free", TestMp4.zeros(8)), base)),
      ("no moov", Array(base[0..<moov.offset])),
      ("no mdat", TestMp4.concat(Array(base[0..<ftypEnd]), Array(base[moov.offset...]))),
      ("a chunk offset outside the mdat", try withFirstChunkOffset(base, Int64(mdat.offset))),
      (
        "a chunk offset past the mdat",
        try withFirstChunkOffset(base, Int64(mdat.offset) + mdat.size + 1)
      ),
      ("a track with no chunk offsets", try withFirstChunkOffsetsRenamed(base, "co6x")),
      ("a truncated file", Array(base[0..<base.count - 1])),
      ("an empty file", []),
    ]
    for (name, bytes) in cases {
      let file = try folder.newFile(bytes, name: "out.mp4")

      #expect(
        try !Mp4MoovFirst.moveMoovFirst(
          fileAt: file, checkpoint: { throw Stopped(message: "\(name): nothing to move") }),
        "\(name)")
      #expect(try TemporaryFolder.bytes(file) == bytes, "\(name)")
    }
  }

  // MARK: - Not in Mp4MoovFirstTest: the bounds it states

  @Test("moves a moov of up to maxMoovBytes and leaves a larger one where it is")
  func boundsTheMoov() throws {
    let base = try TemporaryFolder.bytes(
      TestRecordings.muxMoovLast(newFile(), seconds: 2, fps: 30))
    let moovSize = Int(try top(base, "moov").size)
    // A zeroed skip box in the moov brings it to the limit, then one byte past it
    func padded(to size: Int64) -> [UInt8] {
      TestMp4.insertInto(base, "moov", TestMp4.box("skip", TestMp4.zeros(Int(size) - moovSize - 8)))
    }
    let atLimit = try folder.newFile(padded(to: Mp4MoovFirst.maxMoovBytes), name: "at.mp4")
    let pastLimit = padded(to: Mp4MoovFirst.maxMoovBytes + 1)
    let past = try folder.newFile(pastLimit, name: "past.mp4")
    let before = try TestMp4.samples(TemporaryFolder.bytes(atLimit))

    #expect(try Mp4MoovFirst.moveMoovFirst(fileAt: atLimit, checkpoint: {}))
    let moved = try TemporaryFolder.bytes(atLimit)
    #expect(TestMp4.topLevel(moved) == ["ftyp", "moov", "mdat"])
    #expect(try top(moved, "moov").size == Mp4MoovFirst.maxMoovBytes)
    try expectSameSamples(before, TestMp4.samples(moved))
    #expect(try !Mp4MoovFirst.moveMoovFirst(fileAt: past, checkpoint: {}))
    #expect(try TemporaryFolder.bytes(past) == pastLimit)
  }

  @Test("creates a missing file empty and answers false, as RandomAccessFile opens it")
  func createsAMissingFileEmpty() throws {
    let missing = folder.newURL("missing.mp4")

    #expect(try !Mp4MoovFirst.moveMoovFirst(fileAt: missing, checkpoint: {}))
    #expect(try TemporaryFolder.bytes(missing).isEmpty)
  }

  @Test("moves the samples in pieces of one byte as well")
  func movesInOneBytePieces() throws {
    let file = try TestRecordings.muxMoovLast(newFile(), seconds: 1, fps: 10)
    let before = try TestMp4.samples(TemporaryFolder.bytes(file))
    var checks = 0

    #expect(
      try Mp4MoovFirst.moveMoovFirst(fileAt: file, checkpoint: { checks += 1 }, chunkBytes: 1))
    let rewritten = try TemporaryFolder.bytes(file)
    #expect(TestMp4.topLevel(rewritten) == ["ftyp", "moov", "mdat"])
    #expect(Int64(checks) == (try top(rewritten, "mdat").size))
    try expectSameSamples(before, TestMp4.samples(rewritten))
  }

  // MARK: - Fixtures

  private func newFile() -> URL { folder.newURL("out.mp4") }

  private func top(_ bytes: [UInt8], _ type: String) throws -> TestMp4.Box {
    let found = TestMp4.boxes(bytes).filter { $0.path == type }
    try #require(found.count == 1, "\(found.count) top-level \(type) boxes")
    return found[0]
  }

  /// What the top-level box of `type` holds, after its header.
  private func content(_ bytes: [UInt8], _ type: String) throws -> [UInt8] {
    let box = try top(bytes, type)
    return Array(bytes[box.offset + box.headerSize..<box.offset + Int(box.size)])
  }

  /// The moov's bytes with the entries of every `stco` and `co64` zeroed: what moving the samples
  /// leaves as it was.
  private func moovWithoutChunkOffsets(_ bytes: [UInt8]) throws -> [UInt8] {
    let moov = try top(bytes, "moov")
    var copy = Array(bytes[moov.offset..<moov.offset + Int(moov.size)])
    for table in TestMp4.boxes(bytes) where table.type == "stco" || table.type == "co64" {
      let from = table.offset - moov.offset + table.headerSize + 8
      let to = table.offset - moov.offset + Int(table.size)
      copy.replaceSubrange(from..<to, with: TestMp4.zeros(to - from))
    }
    return copy
  }

  /// The first track's chunk offsets: a `co64`, as Media3's muxer writes every one, or an `stco`.
  private func firstChunkOffsets(_ bytes: [UInt8]) throws -> TestMp4.Box {
    try #require(TestMp4.boxes(bytes).first { $0.type == "co64" || $0.type == "stco" })
  }

  /// `bytes` with the first chunk offset of the first track set to `offset`.
  private func withFirstChunkOffset(_ bytes: [UInt8], _ offset: Int64) throws -> [UInt8] {
    let table = try firstChunkOffsets(bytes)
    let at = table.offset + table.headerSize + 8
    var copy = bytes
    if table.type == "co64" {
      copy.replaceSubrange(at..<at + 8, with: TestMp4.long(offset))
    } else {
      copy.replaceSubrange(at..<at + 4, with: TestMp4.int(Int(offset)))
    }
    return copy
  }

  /// `bytes` with the first track's chunk offsets renamed to `type`, which nothing reads as chunk
  /// offsets.
  private func withFirstChunkOffsetsRenamed(_ bytes: [UInt8], _ type: String) throws -> [UInt8] {
    let table = try firstChunkOffsets(bytes)
    var copy = bytes
    copy.replaceSubrange(table.offset + 4..<table.offset + 8, with: TestMp4.usAscii(type))
    return copy
  }

  private func expectSameSamples(_ expected: [[[UInt8]]], _ actual: [[[UInt8]]]) throws {
    try #require(expected.map(\.count) == actual.map(\.count))
    for (track, samples) in expected.enumerated() {
      // Each sample is its own, so one read from the wrong place shows
      #expect(Set(samples).count == samples.count, "track \(track)")
      for (index, sample) in samples.enumerated() where sample != actual[track][index] {
        Issue.record("track \(track), sample \(index) differs")
        return
      }
    }
  }
}
