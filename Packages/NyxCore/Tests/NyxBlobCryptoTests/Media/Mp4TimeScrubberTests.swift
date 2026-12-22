import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// `Mp4TimeScrubber`, the iOS step between AVFoundation's muxer and the guard
/// (`docs/protocols/attachments.md`, "On the device"): every container time zero, every `udta`,
/// `meta` and `uuid` box a zeroed `free` box of the same size, every padding box zeroed, nothing
/// else of the file changed, and a file that does not read left as it was. Android has no such
/// step, so there is no Android test to port.
struct Mp4TimeScrubberTests {
  private let folder: TemporaryFolder

  init() throws {
    folder = try TemporaryFolder("Mp4TimeScrubberTests")
  }

  /// A camera's clock in seconds since 1904, as AVFoundation writes it.
  private static let clock: Int64 = 3_900_000_000

  @Test(
    "should zero the times of the mvhd and of every tkhd and mdhd in either version, which the guard then passes",
    arguments: [0, 1])
  func zeroesEveryTime(version: Int) throws {
    // Given - a video and an audio track, every time stamped
    let stamped = TestMp4.file(
      version: version,
      mvhd: TestMp4.mvhd(version: version, creation: Self.clock, modification: Self.clock + 1),
      traks: [
        TestMp4.videoTrak(
          version: version,
          tkhd: TestMp4.tkhd(version: version, creation: Self.clock, modification: 7),
          mdhd: TestMp4.mdhd(version: version, creation: 9, modification: Self.clock)),
        TestMp4.audioTrak(
          version: version,
          tkhd: TestMp4.tkhd(version: version, creation: 1, modification: 2, trackId: 2),
          mdhd: TestMp4.mdhd(version: version, creation: 3, modification: 4)),
      ])
    let file = try folder.newFile(stamped, name: "stamped.mp4")
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .rejected(found: "mvhd time"))

    // When
    let scrubbed = try Mp4TimeScrubber.scrub(fileAt: file)

    // Then - every time zero, the guard passes it
    #expect(scrubbed)
    let bytes = try TemporaryFolder.bytes(file)
    #expect(TestMp4.times(bytes, "mvhd") == [[0, 0]])
    #expect(TestMp4.times(bytes, "tkhd") == [[0, 0], [0, 0]])
    #expect(TestMp4.times(bytes, "mdhd") == [[0, 0], [0, 0]])
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .clean)
    // ...and it is the file without a clock, byte for byte
    let unstamped = TestMp4.file(
      version: version,
      traks: [
        TestMp4.videoTrak(version: version),
        TestMp4.audioTrak(version: version, tkhd: TestMp4.tkhd(version: version, trackId: 2)),
      ])
    #expect(bytes == unstamped)
  }

  @Test(
    "should turn every udta, meta and uuid box into a zeroed free box of its size, so no offset moves"
  )
  func freesTheMetadataBoxes() throws {
    // Given - a location in the movie's udta, a meta in the track, a udta in the sample entry
    // and an XMP uuid at the top
    let location = TestMp4.container("udta", TestMp4.box("©xyz", Array("+48.8577+002.2950/".utf8)))
    let meta = TestMp4.fullBox(
      "meta", 0, TestMp4.fullBox("hdlr", 0, [UInt8](repeating: 9, count: 20)))
    var bytes = TestMp4.file(
      traks: [
        TestMp4.audioTrak(sampleEntryExtra: TestMp4.container("udta", TestMp4.box("name", [1])))
      ])
    bytes = TestMp4.insertInto(bytes, "moov", location)
    bytes = TestMp4.insertInto(bytes, "moov/trak", meta)
    bytes += TestMp4.box("uuid", [UInt8](repeating: 0xBE, count: 32))
    let before = TestMp4.boxes(bytes)
    let file = try folder.newFile(bytes, name: "located.mp4")

    // When
    #expect(try Mp4TimeScrubber.scrub(fileAt: file))

    // Then - each became a free box of the same size, holding zeros
    let after = try TemporaryFolder.bytes(file)
    #expect(after.count == bytes.count)
    let types = TestMp4.boxes(after).map(\.type)
    #expect(!types.contains("udta") && !types.contains("meta") && !types.contains("uuid"))
    for box in before where ["udta", "meta", "uuid"].contains(box.type) {
      let at = box.offset
      #expect(TestMp4.latin1(after[at + 4..<at + 8]) == "free")
      #expect(TestMp4.uint32(after, at) == UInt32(box.size))
      #expect(after[at + 8..<at + Int(box.size)].allSatisfy { $0 == 0 })
    }
    // ...the samples where they were, and the guard passes the file
    #expect(TestMp4.samples(after) == TestMp4.samples(bytes))
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .clean)
  }

  @Test("should zero a padding box that holds anything, and leave the samples alone")
  func zeroesPadding() throws {
    // Given - the streamable layout with an old moov's bytes left in its reserve
    let mdat = [UInt8](repeating: 5, count: 256)
    var bytes = TestMp4.streamableVideo(mdat: mdat)
    let free = try #require(TestMp4.boxes(bytes).first { $0.type == "free" })
    for index in free.offset + 8..<free.offset + Int(free.size) { bytes[index] = 0x6D }
    let file = try folder.newFile(bytes, name: "reserve.mp4")
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .rejected(found: "free"))

    // When
    #expect(try Mp4TimeScrubber.scrub(fileAt: file))

    // Then
    #expect(try TemporaryFolder.bytes(file) == TestMp4.streamableVideo(mdat: mdat))
    #expect(ContainerMetadataGuard.checkMp4(fileAt: file) == .clean)
  }

  @Test("should leave a file that does not read as it was")
  func leavesWhatDoesNotRead() throws {
    let stamped = TestMp4.file(mvhd: TestMp4.mvhd(creation: Self.clock))
    // A box that runs past its parent: the moov one byte too long
    var overrun = stamped
    let moov = try #require(TestMp4.boxes(stamped).first { $0.path == "moov" })
    overrun.replaceSubrange(
      moov.offset..<moov.offset + 4, with: TestMp4.int(Int(moov.size) + 1))
    // A version of mvhd that has no times where 0 and 1 have them
    var version = stamped
    let mvhd = try #require(TestMp4.boxes(stamped).first { $0.type == "mvhd" })
    version[mvhd.offset + 8] = 2
    let cases: [(String, [UInt8])] = [
      ("cut off", Array(stamped.dropLast(1))),
      ("a box past its parent", overrun),
      ("mvhd version 2", version),
      ("empty", []),
      ("nesting past the limit", TestMp4.ftyp() + nested(depth: Mp4TimeScrubber.maxDepth + 1)),
    ]
    for (name, bytes) in cases {
      let file = try folder.newFile(bytes, name: "case.mp4")

      #expect(try !Mp4TimeScrubber.scrub(fileAt: file), "\(name)")
      #expect(try TemporaryFolder.bytes(file) == bytes, "\(name)")
    }
  }

  @Test("should walk a file nested as deep as the limit")
  func walksToTheLimit() throws {
    let bytes = TestMp4.ftyp() + nested(depth: Mp4TimeScrubber.maxDepth)
    let file = try folder.newFile(bytes, name: "deep.mp4")

    #expect(try Mp4TimeScrubber.scrub(fileAt: file))
    #expect(try TemporaryFolder.bytes(file) == bytes)
  }

  /// A moov with trak in trak inside it, down to a leaf at `depth`: the number of boxes around it.
  private func nested(depth: Int) -> [UInt8] {
    var inner = TestMp4.box("mdat", [1, 2, 3])
    for _ in 1..<depth { inner = TestMp4.container("trak", inner) }
    return TestMp4.container("moov", inner)
  }
}
