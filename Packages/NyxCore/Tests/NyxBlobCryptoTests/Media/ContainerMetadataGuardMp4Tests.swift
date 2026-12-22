import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `ContainerMetadataGuardMp4Test`, the MP4 half of
/// `ContainerMetadataGuard` (`docs/protocols/attachments.md`, "On the device"): the creation and
/// modification times in mvhd, and in every track's tkhd and mdhd, are zero in either version of
/// those boxes, and no `udta`, `meta` or `uuid` box sits anywhere in the tree. A file that is cut
/// off or does not parse is refused. The inputs are written box by box (`TestMp4`).
struct ContainerMetadataGuardMp4Tests {
  private let folder: TemporaryFolder

  init() throws {
    folder = try TemporaryFolder("ContainerMetadataGuardMp4Tests")
  }

  private func check(_ bytes: [UInt8]) throws -> GuardResult {
    ContainerMetadataGuard.checkMp4(fileAt: try folder.newFile(bytes, name: "file.mp4"))
  }

  // MARK: - What passes

  @Test("should pass a file whose every time is zero, in version 0 boxes")
  func passesVersion0() throws {
    #expect(try check(TestMp4.file(version: 0)) == .clean)
  }

  @Test("should pass a file whose every time is zero, in version 1 boxes")
  func passesVersion1() throws {
    #expect(try check(TestMp4.file(version: 1)) == .clean)
  }

  @Test("should pass two tracks with zero times, a free box and an mdat with a 64-bit size")
  func passesTwoTracksFreeAndLargeMdat() throws {
    // Given - the layout the muxer writes, with its mdat first and the moov at the end
    let moov = TestMp4.container(
      "moov", TestMp4.mvhd(), TestMp4.audioTrak(), TestMp4.audioTrak(tkhd: TestMp4.tkhd(trackId: 2))
    )
    let file = TestMp4.concat(
      TestMp4.ftyp(), TestMp4.box("free", TestMp4.zeros(32)),
      TestMp4.largeMdat([UInt8](repeating: 9, count: 100)), moov)

    // When / Then
    #expect(try check(file) == .clean)
  }

  @Test(
    "should pass a video in every layout the streamable muxer writes, the moov before or after the mdat"
  )
  func passesEveryStreamableLayout() throws {
    // Given - a video and an audio track, as the transcoder's muxer writes them
    let moov = TestMp4.container(
      "moov", TestMp4.mvhd(), TestMp4.videoTrak(), TestMp4.audioTrak(tkhd: TestMp4.tkhd(trackId: 2))
    )
    let ftyp = TestMp4.ftyp()
    let free = TestMp4.box("free", TestMp4.zeros(400))
    let mdat = TestMp4.largeMdat([UInt8](repeating: 5, count: 256))
    let layouts: [(String, [UInt8])] = [
      ("ftyp, moov, mdat", TestMp4.concat(ftyp, moov, mdat)),
      ("ftyp, free, moov, mdat", TestMp4.concat(ftyp, free, moov, mdat)),
      // The moov in its reserve, and what is left of the reserve after it
      ("ftyp, moov, free, mdat", TestMp4.concat(ftyp, moov, free, mdat)),
      // A moov that outgrew its reserve goes after the samples, the reserve left empty
      ("ftyp, free, mdat, moov", TestMp4.concat(ftyp, free, mdat, moov)),
    ]

    // When / Then
    for (layout, file) in layouts {
      #expect(try check(file) == .clean, "\(layout)")
    }
    #expect(try check(TestMp4.streamableVideo()) == .clean)
  }

  @Test(
    "should refuse a time in the video track's tkhd or mdhd, and a udta in its sample entry")
  func refusesVideoTrackTimesAndUdta() throws {
    let tkhd = TestMp4.streamableVideo(
      traks: [TestMp4.videoTrak(tkhd: TestMp4.tkhd(creation: 3_900_000_000))])
    let mdhd = TestMp4.streamableVideo(
      traks: [TestMp4.videoTrak(mdhd: TestMp4.mdhd(modification: 9))])
    let udta = TestMp4.streamableVideo(traks: [
      TestMp4.videoTrak(
        sampleEntryExtra: TestMp4.container("udta", TestMp4.box("©mod", Array("Pixel 9".utf8))))
    ])

    #expect(try check(tkhd) == .rejected(found: "tkhd time"))
    #expect(try check(mdhd) == .rejected(found: "mdhd time"))
    #expect(try check(udta) == .rejected(found: "udta"))
  }

  @Test("should refuse a free box that holds anything but zeros, wherever it sits")
  func refusesNonZeroPadding() throws {
    // Given - an earlier moov left in the reserve, with the clock in it, and a byte in a
    // free box inside the movie
    let moovLeftBehind = TestMp4.concat(
      TestMp4.ftyp(), TestMp4.container("moov", TestMp4.mvhd(), TestMp4.audioTrak()),
      TestMp4.box("free", TestMp4.mvhd(creation: 3_900_000_000)),
      TestMp4.box("mdat", TestMp4.zeros(16)))
    var oneByte = TestMp4.zeros(64)
    oneByte[63] = 1
    let inMoov = TestMp4.insertInto(TestMp4.file(), "moov", TestMp4.box("free", oneByte))
    let skip = TestMp4.concat(TestMp4.file(), TestMp4.box("skip", Array("Lavf61".utf8)))

    // When / Then
    #expect(try check(moovLeftBehind) == .rejected(found: "free"))
    #expect(try check(inMoov) == .rejected(found: "free"))
    #expect(try check(skip) == .rejected(found: "skip"))
    // ...while an empty one, and one of zeros, pass
    let empty = TestMp4.concat(
      TestMp4.ftyp(), TestMp4.box("free", []),
      TestMp4.container("moov", TestMp4.mvhd(), TestMp4.audioTrak()),
      TestMp4.box("mdat", TestMp4.zeros(8)))
    #expect(try check(empty) == .clean)
    #expect(
      try check(
        TestMp4.insertInto(TestMp4.file(), "moov", TestMp4.box("skip", TestMp4.zeros(100_000))))
        == .clean)
  }

  @Test("should pass a last box whose size runs to the end of the file")
  func passesALastBoxToTheEnd() throws {
    // Given - an mdat of size 0, which the format reads as "to the end"
    let file = TestMp4.concat(
      TestMp4.ftyp(), TestMp4.container("moov", TestMp4.mvhd(), TestMp4.audioTrak()),
      TestMp4.int(0), Array("mdat".utf8), TestMp4.zeros(40))

    // When / Then
    #expect(try check(file) == .clean)
  }

  // MARK: - The times

  @Test("should refuse a creation or a modification time in mvhd, in either version")
  func refusesMvhdTimes() throws {
    for version in 0...1 {
      let creation = TestMp4.file(
        version: version, mvhd: TestMp4.mvhd(version: version, creation: 3_800_000_000))
      let modification = TestMp4.file(
        version: version, mvhd: TestMp4.mvhd(version: version, modification: 1))

      #expect(try check(creation) == .rejected(found: "mvhd time"), "version \(version) creation")
      #expect(
        try check(modification) == .rejected(found: "mvhd time"),
        "version \(version) modification")
    }
  }

  @Test("should refuse a time in the tkhd or the mdhd of any track, in either version")
  func refusesTrackTimes() throws {
    for version in 0...1 {
      let tkhd = TestMp4.file(
        version: version,
        traks: [
          TestMp4.audioTrak(version: version),
          TestMp4.audioTrak(
            version: version, tkhd: TestMp4.tkhd(version: version, modification: 42, trackId: 2)),
        ])
      let mdhd = TestMp4.file(
        version: version,
        traks: [
          TestMp4.audioTrak(version: version, mdhd: TestMp4.mdhd(version: version, creation: 42))
        ])

      #expect(try check(tkhd) == .rejected(found: "tkhd time"), "version \(version) tkhd")
      #expect(try check(mdhd) == .rejected(found: "mdhd time"), "version \(version) mdhd")
    }
  }

  @Test("should refuse a time in only the upper half of a version 1 time")
  func refusesAnUpperHalfTime() throws {
    // Given - a 64-bit time whose low 32 bits are zero
    let file = TestMp4.file(version: 1, mvhd: TestMp4.mvhd(version: 1, creation: 1 << 32))

    // When / Then
    #expect(try check(file) == .rejected(found: "mvhd time"))
  }

  @Test("should refuse a version of mvhd, tkhd or mdhd that it cannot read")
  func refusesAnUnknownVersion() throws {
    let mvhd = TestMp4.file(mvhd: TestMp4.fullBox("mvhd", 2, TestMp4.zeros(108)))
    let tkhd = TestMp4.file(traks: [
      TestMp4.audioTrak(tkhd: TestMp4.fullBox("tkhd", 2, TestMp4.zeros(92)))
    ])

    #expect(try check(mvhd) == .rejected(found: "mvhd version"))
    #expect(try check(tkhd) == .rejected(found: "tkhd version"))
  }

  // MARK: - The metadata boxes

  @Test("should refuse a udta, meta or uuid box at any depth")
  func refusesMetadataBoxesAtAnyDepth() throws {
    let udta = TestMp4.container(
      "udta", TestMp4.box("©xyz", Array("+48.8577+002.2950/".utf8)))
    let meta = TestMp4.fullBox("meta", 0, TestMp4.fullBox("hdlr", 0, TestMp4.zeros(20)))
    let uuid = TestMp4.box("uuid", TestMp4.zeros(16) + Array("<x:xmpmeta/>".utf8))
    let file = TestMp4.file()

    let cases: [(String, [UInt8], String)] = [
      ("udta at the top", TestMp4.concat(file, udta), "udta"),
      ("udta in moov", TestMp4.insertInto(file, "moov", udta), "udta"),
      ("udta in a track", TestMp4.insertInto(file, "moov/trak", udta), "udta"),
      ("meta in moov", TestMp4.insertInto(file, "moov", meta), "meta"),
      ("meta in minf", TestMp4.insertInto(file, "moov/trak/mdia/minf", meta), "meta"),
      (
        "meta in the sample table", TestMp4.insertInto(file, "moov/trak/mdia/minf/stbl", meta),
        "meta"
      ),
      ("uuid at the top", TestMp4.concat(file, uuid), "uuid"),
      ("uuid in a track", TestMp4.insertInto(file, "moov/trak", uuid), "uuid"),
    ]
    for (name, input, found) in cases {
      #expect(try check(input) == .rejected(found: found), "\(name)")
    }
  }

  @Test("should refuse a udta inside the audio sample entry")
  func refusesUdtaInTheAudioSampleEntry() throws {
    // Given - the box after the esds, inside the mp4a entry
    let udta = TestMp4.container("udta", TestMp4.box("name", Array("Pixel".utf8)))
    let file = TestMp4.file(traks: [TestMp4.audioTrak(sampleEntryExtra: udta)])

    // When / Then
    #expect(try check(file) == .rejected(found: "udta"))
  }

  // MARK: - What does not parse

  @Test("should refuse a file cut off at any point")
  func refusesAFileCutOffAnywhere() throws {
    let whole = TestMp4.file()
    for length in 0..<whole.count {
      let result = try check(Array(whole[0..<length]))

      #expect(result != .clean, "cut at \(length): \(result)")
    }
  }

  @Test("should refuse a file that does not start with ftyp")
  func refusesAFileWithoutFtypFirst() throws {
    let file = TestMp4.file()
    let ftyp = TestMp4.ftyp()
    let moovFirst = Array(file[ftyp.count...]) + ftyp

    #expect(try check(moovFirst) == .rejected(found: "no ftyp"))
  }

  @Test(
    "should refuse a file with no moov, no mvhd, no track, a track without its headers, or no mdat"
  )
  func refusesMissingBoxes() throws {
    let noMoov = TestMp4.concat(TestMp4.ftyp(), TestMp4.box("mdat", TestMp4.zeros(8)))
    let noMdat = TestMp4.concat(
      TestMp4.ftyp(), TestMp4.container("moov", TestMp4.mvhd(), TestMp4.audioTrak()))
    let noMvhd = TestMp4.concat(TestMp4.ftyp(), TestMp4.container("moov", TestMp4.audioTrak()))
    let noTrack = TestMp4.concat(TestMp4.ftyp(), TestMp4.container("moov", TestMp4.mvhd()))
    let noTkhd = TestMp4.concat(
      TestMp4.ftyp(),
      TestMp4.container(
        "moov", TestMp4.mvhd(), TestMp4.container("trak", TestMp4.container("mdia", TestMp4.mdhd()))
      ))
    let noMdhd = TestMp4.concat(
      TestMp4.ftyp(),
      TestMp4.container(
        "moov", TestMp4.mvhd(), TestMp4.container("trak", TestMp4.tkhd(), TestMp4.container("mdia"))
      ))
    let twoMoov = TestMp4.concat(
      TestMp4.file(), TestMp4.container("moov", TestMp4.mvhd(), TestMp4.audioTrak()))

    #expect(try check(noMoov) == .rejected(found: "no moov"))
    #expect(try check(noMdat) == .rejected(found: "no mdat"))
    #expect(try check(noMvhd) == .rejected(found: "no mvhd"))
    #expect(try check(noTrack) == .rejected(found: "no track"))
    #expect(try check(noTkhd) == .rejected(found: "no tkhd"))
    #expect(try check(noMdhd) == .rejected(found: "no mdhd"))
    #expect(try check(twoMoov) == .rejected(found: "second moov"))
  }

  @Test("should refuse a box shorter than its header or longer than its parent")
  func refusesBadBoxSizes() throws {
    // Given - a child of moov whose size runs past moov's end, and a box that claims 4 bytes
    let file = TestMp4.file()
    let mvhd = try #require(TestMp4.boxes(file).first { $0.type == "mvhd" })
    var overrun = file
    overrun.replaceSubrange(mvhd.offset..<mvhd.offset + 4, with: TestMp4.int(100_000))
    var tooShort = file
    tooShort.replaceSubrange(mvhd.offset..<mvhd.offset + 4, with: TestMp4.int(4))

    // When / Then
    #expect(try check(overrun) != .clean)
    #expect(try check(overrun) == .rejected(found: "malformed box"))
    #expect(try check(tooShort) == .rejected(found: "malformed box"))
  }

  @Test("should refuse a sample entry it does not know")
  func refusesAnUnknownSampleEntry() throws {
    // Given - the mp4a entry renamed
    let file = TestMp4.file()
    let entry = try #require(TestMp4.boxes(file).first { $0.type == "mp4a" })
    var renamed = file
    renamed.replaceSubrange(entry.offset + 4..<entry.offset + 8, with: Array("lpcm".utf8))

    // When / Then
    #expect(try check(renamed) == .rejected(found: "sample entry"))
  }

  @Test("should refuse something that is not an MP4 at all")
  func refusesWhatIsNotAnMp4() throws {
    #expect(try check(Array("not a movie at all, just text".utf8)) != .clean)
    #expect(try check([]) != .clean)
  }

  // MARK: - Not in ContainerMetadataGuardMp4Test: the bounds the walk states

  @Test("nests boxes 16 deep and refuses a 17th level")
  func boundsTheNesting() throws {
    // edts in moov sits at depth 1; each edts inside it one deeper
    func nested(_ levels: Int) -> [UInt8] {
      (1..<levels).reduce(TestMp4.container("edts")) { inner, _ in
        TestMp4.container("edts", inner)
      }
    }

    #expect(
      try check(TestMp4.insertInto(TestMp4.file(), "moov", nested(Mp4Check.maxDepth))) == .clean)
    #expect(
      try check(TestMp4.insertInto(TestMp4.file(), "moov", nested(Mp4Check.maxDepth + 1)))
        == .rejected(found: "too deep"))
  }

  @Test("refuses a type that is not four printable characters, and takes ©")
  func refusesUnprintableTypes() throws {
    let control = TestMp4.concat(TestMp4.file(), TestMp4.int(8) + [0x66, 0x72, 0x65, 0x01])
    let copyright = TestMp4.insertInto(
      TestMp4.file(), "moov/trak", TestMp4.int(8) + [0xA9, 0x6E, 0x61, 0x6D])

    #expect(try check(control) == .rejected(found: "malformed box"))
    #expect(try check(copyright) == .clean)
  }

  @Test("reads a size of zero as to the end at the top level only")
  func readsSizeZeroAtTheTopOnly() throws {
    let inMoov = TestMp4.insertInto(TestMp4.file(), "moov", TestMp4.int(0) + Array("free".utf8))

    #expect(try check(inMoov) == .rejected(found: "malformed box"))
  }

  @Test("refuses a 64-bit size past Int64.max and one past the end of the file")
  func refusesHuge64BitSizes() throws {
    let head = TestMp4.concat(
      TestMp4.ftyp(), TestMp4.container("moov", TestMp4.mvhd(), TestMp4.audioTrak()))
    let pastMax = head + TestMp4.int(1) + Array("mdat".utf8) + [0x80] + TestMp4.zeros(7)
    let pastEnd = head + TestMp4.int(1) + Array("mdat".utf8) + TestMp4.long(1 << 40)

    #expect(try check(pastMax) == .rejected(found: "malformed box"))
    #expect(try check(pastEnd) == .rejected(found: "truncated"))
  }

  @Test("reads a free box to its last byte, past the first 16 KiB piece")
  func readsPaddingToItsLastByte() throws {
    // A byte at the first offset of the second piece, and at the last byte of the box
    let size = 40_000
    for index in [16 * 1_024, size - 1] {
      var payload = TestMp4.zeros(size)
      payload[index] = 1
      let file = TestMp4.insertInto(TestMp4.file(), "moov", TestMp4.box("free", payload))

      #expect(try check(file) == .rejected(found: "free"), "byte \(index)")
    }
  }

  @Test("calls a file it cannot open unreadable")
  func callsAMissingFileUnreadable() {
    #expect(
      ContainerMetadataGuard.checkMp4(fileAt: folder.newURL("missing.mp4"))
        == .rejected(found: "unreadable"))
  }
}
