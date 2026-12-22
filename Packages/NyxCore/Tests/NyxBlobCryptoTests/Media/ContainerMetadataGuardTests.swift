import Foundation
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `ContainerMetadataGuardTest`, the image half of
/// `ContainerMetadataGuard` (`docs/protocols/attachments.md`, "On the device"): a JPEG holds only
/// the segments a picture needs, wherever a segment sits, and a PNG holds none of the text, EXIF
/// or time chunks. The inputs are written byte by byte (`TestJpeg`, `TestPng`, `TestImages`), so
/// each case carries exactly the segment or chunk it names.
struct ContainerMetadataGuardTests {
  private let folder: TemporaryFolder

  /// SOI, a JFIF APP0, DQT, SOF0, SOS, two entropy-coded bytes, EOI.
  private let jpeg = TestJpeg.header(width: 64, height: 48)

  /// The signature, IHDR, one IDAT and IEND.
  private let png = TestPng.header(width: 64, height: 48)

  init() throws {
    folder = try TemporaryFolder("ContainerMetadataGuardTests")
  }

  // MARK: - JPEG

  @Test("should pass a JPEG of only the segments a picture needs")
  func passesABareJpeg() {
    #expect(ContainerMetadataGuard.checkImage(jpeg) == .clean)
  }

  @Test("should pass a JPEG whose scans hold stuffed bytes and restart markers")
  func passesStuffedBytesAndRestartMarkers() {
    // Given - a restart interval, Huffman tables, and two scans
    let scan = TestImages.segment(0xDA, [1, 1, 0, 0, 0x3F, 0])
    let entropy: [UInt8] = [0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD0, 0x56, 0xFF, 0xFF, 0xD7, 0x78]
    var image: [UInt8] = [0xFF, 0xD8]
    image += TestImages.segment(0xE0, Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0])
    image += TestImages.segment(0xDB, [0] + [UInt8](repeating: 1, count: 64))
    image += TestImages.segment(0xDD, [0, 4])
    image += TestImages.segment(0xC2, [8, 0, 48, 0, 64, 1, 1, 0x11, 0])
    image += TestImages.segment(0xC4, [0] + [UInt8](repeating: 0, count: 16))
    image += scan + entropy
    image += TestImages.segment(0xC4, [0x10] + [UInt8](repeating: 0, count: 16))
    image += scan + entropy
    image += [0xFF, 0xD9]

    // When / Then
    #expect(ContainerMetadataGuard.checkImage(image) == .clean)
  }

  @Test("should refuse each of APP1 to APP15")
  func refusesApp1ToApp15() {
    for n in 1...15 {
      let image = TestImages.withSegmentAfterSoi(
        jpeg, TestImages.segment(0xE0 + UInt8(n), Array("Exif\0\0".utf8)))

      #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: "APP\(n)"), "APP\(n)")
    }
  }

  @Test("should refuse a comment")
  func refusesAComment() {
    let image = TestImages.withSegmentAfterSoi(
      jpeg, TestImages.segment(0xFE, Array("Taken at home".utf8)))

    #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: "COM"))
  }

  @Test("should find a segment that follows a scan")
  func findsASegmentAfterAScan() {
    // Given - a comment and an APP1 between the entropy-coded data and EOI
    for (marker, name) in [(UInt8(0xFE), "COM"), (0xE1, "APP1")] {
      let image =
        Array(jpeg[0..<jpeg.count - 2])
        + TestImages.segment(marker, [UInt8](repeating: 0, count: 8))
        + Array(jpeg[(jpeg.count - 2)...])

      // When / Then
      #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: name), "\(name)")
    }
  }

  @Test("should refuse an APP0 that is more than a bare JFIF header")
  func refusesAnApp0BeyondBareJfif() {
    // Given - a JFIF header carrying a 1 x 1 thumbnail, and a JFXX extension
    let withThumbnail = TestImages.segment(
      0xE0, Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 1, 1, 9, 9, 9])
    let jfxx = TestImages.segment(
      0xE0, Array("JFXX".utf8) + [0, 0x10] + [UInt8](repeating: 0, count: 8))

    for app0 in [withThumbnail, jfxx] {
      let image = TestImages.withSegmentAfterSoi(jpeg, app0)

      // When / Then
      #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: "APP0"))
    }
  }

  @Test("should refuse every marker outside the allowlist")
  func refusesMarkersOutsideTheAllowlist() {
    // DAC, JPG, DNL, DHP, EXP, JPG0 and JPG13
    for marker: UInt8 in [0xCC, 0xC8, 0xDC, 0xDE, 0xDF, 0xF0, 0xFD] {
      let image = TestImages.withSegmentAfterSoi(
        jpeg, TestImages.segment(marker, [UInt8](repeating: 0, count: 4)))

      let result = ContainerMetadataGuard.checkImage(image)

      let hex = String(marker, radix: 16)
      #expect(result == .rejected(found: "FF" + hex.uppercased()), "\(hex)")
    }
  }

  @Test("should refuse anything after EOI")
  func refusesDataAfterEoi() {
    #expect(
      ContainerMetadataGuard.checkImage(jpeg + [0x47, 0x50, 0x53])
        == .rejected(found: "data after EOI"))
  }

  @Test("should refuse a JPEG that ends early or holds no picture")
  func refusesAShortOrPicturelessJpeg() {
    // Given - one cut before EOI, one cut inside a segment, and one without a frame
    let cases = [
      Array(jpeg[0..<jpeg.count - 2]),
      Array(jpeg[0..<24]),
      TestJpeg.header(width: 64, height: 48, withFrame: false),
    ]

    for image in cases {
      // When
      let result = ContainerMetadataGuard.checkImage(image)

      // Then
      #expect(result != .clean, "\(result)")
    }
  }

  // MARK: - PNG

  @Test("should pass a PNG of only the chunks a picture needs")
  func passesABarePng() {
    // Given - the colour chunks the platform encoder writes, and two more a picture can use
    let chunks: [(String, [UInt8])] = [
      ("sRGB", [0]), ("sBIT", [8, 8, 8, 8]), ("pHYs", [UInt8](repeating: 0, count: 9)),
      ("gAMA", [UInt8](repeating: 0, count: 4)),
    ]
    let image = chunks.reduce(png) { TestImages.withChunkAfterIhdr($0, $1.0, $1.1) }

    // When / Then
    #expect(ContainerMetadataGuard.checkImage(png) == .clean)
    #expect(ContainerMetadataGuard.checkImage(image) == .clean)
  }

  @Test("should refuse each text, EXIF and time chunk")
  func refusesTextExifAndTimeChunks() {
    for type in ["tEXt", "iTXt", "zTXt", "eXIf", "tIME"] {
      let image = TestImages.withChunkAfterIhdr(png, type, Array("Comment\0Taken at home".utf8))

      #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: type), "\(type)")
    }
  }

  @Test("should find a forbidden chunk after the image data")
  func findsAForbiddenChunkAfterTheImageData() {
    // Given - a tEXt chunk between IDAT and IEND
    let iend = png.count - 12
    let image =
      Array(png[0..<iend]) + TestImages.chunk("tEXt", Array("Author\0Me".utf8))
      + Array(png[iend...])

    // When / Then
    #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: "tEXt"))
  }

  @Test(
    "should refuse a PNG that ends early, carries data after IEND, or does not start with IHDR")
  func refusesAShortTrailedOrHeaderlessPng() {
    let cases = [
      Array(png[0..<png.count - 12]),
      Array(png[0..<20]),
      png + [1, 2, 3],
      Array(png[0..<8]) + TestImages.chunk("sRGB", [0]) + Array(png[8...]),
    ]

    for (index, image) in cases.enumerated() {
      let result = ContainerMetadataGuard.checkImage(image)

      #expect(result != .clean, "case \(index): \(result)")
    }
  }

  // MARK: - Both

  @Test("should refuse what is neither a JPEG nor a PNG")
  func refusesWhatIsNeither() {
    let inputs: [[UInt8]] = [
      Array("GIF89a".utf8) + [UInt8](repeating: 0, count: 16), Array("%PDF-1.7".utf8), [],
    ]
    for bytes in inputs {
      #expect(ContainerMetadataGuard.checkImage(bytes) != .clean)
    }
  }

  @Test("should read a file the way it reads bytes")
  func readsAFileAsItReadsBytes() throws {
    // Given
    let clean = try folder.newFile(jpeg, name: "clean.jpg")
    let tagged = try folder.newFile(
      TestImages.withChunkAfterIhdr(png, "eXIf", [UInt8](repeating: 0, count: 12)),
      name: "tagged.png")

    // When / Then
    #expect(try ContainerMetadataGuard.checkImage(fileAt: clean) == .clean)
    #expect(try ContainerMetadataGuard.checkImage(fileAt: tagged) == .rejected(found: "eXIf"))
  }

  // MARK: - Not in ContainerMetadataGuardTest: each rejection by name, and the bounds

  @Test("names each structural refusal as nyx-android does")
  func namesEachStructuralRefusal() {
    let soi: [UInt8] = [0xFF, 0xD8]
    let sof0 = TestImages.segment(0xC0, [8, 0, 48, 0, 64, 1, 1, 0x11, 0])
    let cases: [([UInt8], String)] = [
      (Array(jpeg[0..<jpeg.count - 2]), "truncated"),
      (Array(jpeg[0..<24]), "truncated"),
      (TestJpeg.header(width: 64, height: 48, withFrame: false), "scan before frame"),
      (soi + sof0 + [0xFF, 0xD9], "no picture"),
      // No FF where a marker must start, and a segment length under 2
      (soi + [0x00, 0xDB], "unreadable"),
      (soi + [0xFF, 0xDB, 0x00, 0x01], "unreadable"),
      (Array(png[0..<png.count - 12]), "truncated"),
      (Array(png[0..<20]), "truncated"),
      (png + [1, 2, 3], "data after IEND"),
      (Array(png[0..<8]) + TestImages.chunk("sRGB", [0]) + Array(png[8...]), "no IHDR"),
      ([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x00], "not a PNG"),
      (Array("GIF89a".utf8) + [UInt8](repeating: 0, count: 16), "not a JPEG or a PNG"),
      (Array("%PDF-1.7".utf8), "not a JPEG or a PNG"),
      // Too short to start either
      ([], "not a JPEG or a PNG"),
      ([0xFF], "not a JPEG or a PNG"),
      ([0xFF, 0xD8], "truncated"),
    ]
    for (index, (image, found)) in cases.enumerated() {
      #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: found), "case \(index)")
    }
  }

  @Test("walks fill bytes before a marker")
  func walksFillBytesBeforeAMarker() {
    // FF FF FF DB: two fill bytes, then DQT
    let image = [0xFF, 0xD8, 0xFF, 0xFF] + Array(jpeg[2...])

    #expect(ContainerMetadataGuard.checkImage(image) == .clean)
  }

  @Test("bounds a PNG chunk at 2^31 - 1 bytes and its type at four letters")
  func boundsAPngChunk() {
    let afterSignature = 8
    func withFirstChunkHeader(_ header: [UInt8]) -> [UInt8] {
      Array(png[0..<afterSignature]) + header + Array(png[(afterSignature + 8)...])
    }

    // One past the limit, then the limit itself, which the file is too short for
    let over = withFirstChunkHeader([0x80, 0, 0, 0] + Array("IHDR".utf8))
    let atLimit = withFirstChunkHeader([0x7F, 0xFF, 0xFF, 0xFF] + Array("IHDR".utf8))
    let notLetters = withFirstChunkHeader([0, 0, 0, 13] + Array("IH1R".utf8))

    #expect(ContainerMetadataGuard.checkImage(over) == .rejected(found: "malformed chunk"))
    #expect(ContainerMetadataGuard.checkImage(atLimit) == .rejected(found: "truncated"))
    #expect(ContainerMetadataGuard.checkImage(notLetters) == .rejected(found: "malformed chunk"))
  }

  @Test("reads an APP0 of the largest length and refuses it")
  func readsTheLargestApp0() {
    // A 16-bit length of FFFF: 65 533 bytes of payload, then the rest of the JPEG
    let large = TestImages.segment(0xE0, Array("JFIF".utf8) + [UInt8](repeating: 0, count: 65_529))
    let image = TestImages.withSegmentAfterSoi(jpeg, large)
    let cutOff = Array(image[0..<1_000])

    #expect(large.count == 2 + 0xFFFF)
    #expect(ContainerMetadataGuard.checkImage(image) == .rejected(found: "APP0"))
    #expect(ContainerMetadataGuard.checkImage(cutOff) == .rejected(found: "truncated"))
  }

  @Test("reads its input in reads of at most 16 KiB, a byte at a time as well")
  func readsInBoundedReads() {
    let image = TestImages.withChunkAfterIhdr(png, "pHYs", [UInt8](repeating: 0, count: 40_000))
    let recording = RecordingSource(DataByteSource(Data(image)))

    #expect(ContainerMetadataGuard.checkImage(recording) == .clean)
    #expect(recording.largestRead <= 16 * 1_024)
    #expect(ContainerMetadataGuard.checkImage(OneByteAtATime(DataByteSource(Data(jpeg)))) == .clean)
    #expect(
      ContainerMetadataGuard.checkImage(OneByteAtATime(DataByteSource(Data(image)))) == .clean)
  }

  @Test("calls an input that fails to read unreadable")
  func callsAFailingInputUnreadable() {
    #expect(ContainerMetadataGuard.checkImage(FailingSource()) == .rejected(found: "unreadable"))
  }

  @Test("throws when the file cannot be opened")
  func throwsWhenTheFileCannotBeOpened() {
    #expect(throws: (any Error).self) {
      try ContainerMetadataGuard.checkImage(fileAt: folder.newURL("missing.jpg"))
    }
  }
}

/// A source whose every read fails.
private final class FailingSource: BlobByteSource {
  struct Failure: Error {}

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int { throw Failure() }
}
