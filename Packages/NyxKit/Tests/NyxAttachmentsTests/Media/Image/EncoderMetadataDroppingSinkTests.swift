import Foundation
import NyxBlobCrypto
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `EncoderMetadataDroppingSink`: what ImageIO writes, without the blocks it adds on its own, and
/// nothing else changed. nyx-android's `IccProfileDroppingStream` has no test of its own; these
/// cases are iOS's.
@Suite("EncoderMetadataDroppingSink")
struct EncoderMetadataDroppingSinkTests {
  private static let exif = TestImages.segment(0xE1, Array("Exif\0\0MM".utf8))
  private static let xmp = TestImages.segment(0xE1, Array("http://ns.adobe.com/xap/1.0/\0x".utf8))
  private static let icc = TestImages.segment(0xE2, Array("ICC_PROFILE\0\u{1}\u{1}abc".utf8))
  private static let otherApp2 = TestImages.segment(0xE2, Array("MPF\0".utf8))
  private static let photoshop = TestImages.segment(0xED, Array("Photoshop 3.0\08BIM".utf8))
  private static let comment = TestImages.segment(0xFE, Array("Taken at home".utf8))

  @Test("should drop ImageIO's Exif, ICC and Photoshop blocks from a JPEG and keep the rest")
  func dropsImageIoJpegBlocks() throws {
    // Given - a JPEG with each of ImageIO's blocks and three others before its scan
    let plain = TestJpeg.header(width: 16, height: 8)
    let jpeg = TestImages.withSegmentAfterSoi(
      plain, Self.exif + Self.xmp + Self.icc + Self.otherApp2 + Self.photoshop + Self.comment)

    for chunk in [jpeg.count, 1, 7] {
      // When - in one write, byte by byte, and in pieces of 7
      let written = try Self.written(.jpeg, jpeg, chunk: chunk)

      // Then - the plain JPEG with the three others in place, in order
      #expect(
        written == TestImages.withSegmentAfterSoi(plain, Self.xmp + Self.otherApp2 + Self.comment),
        "chunk \(chunk)")
    }
  }

  @Test("should pass the scan and anything after it through unchanged")
  func passesScanThrough() throws {
    // Given - a whole picture of more than the header cap, in one write, as ImageIO writes it
    let picture = TestImages.encode(TestImages.noise(256, 256), .jpeg)
    #expect(picture.count > EncoderMetadataDroppingSink.maxHeaderBytes)
    let scan = Array(picture[Self.scanStart(picture)...])

    // When
    let written = try Self.written(.jpeg, picture, chunk: picture.count)

    // Then
    #expect(Array(written.suffix(scan.count)) == scan)
    #expect(TestImages.jpegMarkersBeforeScan(written).allSatisfy { ![0xE1, 0xED].contains($0) })
    #expect(ContainerMetadataGuard.checkImage(written) == .clean)
  }

  @Test("should drop eXIf chunks from a PNG and keep the rest")
  func dropsPngExif() throws {
    let plain = TestPng.header(width: 4, height: 4)
    let png = TestImages.withChunkAfterIhdr(
      TestImages.withChunkAfterIhdr(plain, "eXIf", Array("MM\0*".utf8)), "tEXt", Array("a\0b".utf8))

    for chunk in [png.count, 1, 5] {
      let written = try Self.written(.png, png, chunk: chunk)

      #expect(
        written == TestImages.withChunkAfterIhdr(plain, "tEXt", Array("a\0b".utf8)),
        "chunk \(chunk)")
    }
  }

  @Test("should fail an output that does not start as its format does")
  func failsWrongFormat() {
    let png = TestPng.header(width: 4, height: 4)
    let jpeg = TestJpeg.header(width: 4, height: 4)

    #expect(throws: EncoderOutputError.malformed) { try Self.written(.jpeg, png, chunk: png.count) }
    #expect(throws: EncoderOutputError.malformed) {
      try Self.written(.png, jpeg, chunk: jpeg.count)
    }
  }

  @Test("should fail a malformed segment or chunk before the picture data")
  func failsMalformedHeader() {
    // Given - a segment of length 1, and a chunk whose length is over PNG's own limit
    let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x01, 0, 0]
    let png =
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [0x80, 0, 0, 0]
      + Array("IHDR".utf8)

    #expect(throws: EncoderOutputError.malformed) { try Self.written(.jpeg, jpeg, chunk: 3) }
    #expect(throws: EncoderOutputError.malformed) { try Self.written(.png, png, chunk: 3) }
  }

  @Test("should fail more than the header cap before the picture data")
  func failsLongHeader() {
    // Given - comments of more than 64 KiB before the scan
    let comments = (0..<2).flatMap { _ in
      TestImages.segment(0xFE, [UInt8](repeating: 0x20, count: 40_000))
    }
    let jpeg = TestImages.withSegmentAfterSoi(TestJpeg.header(width: 4, height: 4), comments)

    for chunk in [jpeg.count, 4_096] {
      #expect(throws: EncoderOutputError.headerTooLong) {
        try Self.written(.jpeg, jpeg, chunk: chunk)
      }
    }
  }

  @Test("should fail an output that ended before its picture data")
  func failsEndedOutput() throws {
    let jpeg = Array(TestJpeg.header(width: 4, height: 4).prefix(30))
    let sink = EncoderMetadataDroppingSink(.jpeg, out: DataByteSink())

    try jpeg.withUnsafeBytes { try sink.write($0) }

    #expect(throws: EncoderOutputError.ended) { try sink.finish() }
  }

  // MARK: - Helpers

  /// What reaches the output when `bytes` are written as `format` in pieces of `chunk` bytes.
  private static func written(_ format: BitmapEncoder.Format, _ bytes: [UInt8], chunk: Int) throws
    -> [UInt8]
  {
    let out = DataByteSink()
    let sink = EncoderMetadataDroppingSink(format, out: out)
    var start = 0
    while start < bytes.count {
      let end = min(start + chunk, bytes.count)
      try bytes[start..<end].withUnsafeBytes { try sink.write($0) }
      start = end
    }
    try sink.finish()
    return [UInt8](out.data)
  }

  /// Where the entropy-coded data of `jpeg` starts: past its first SOS segment.
  private static func scanStart(_ jpeg: [UInt8]) -> Int {
    var position = 2
    while jpeg[position + 1] != 0xDA {
      position += 2 + (Int(jpeg[position + 2]) << 8 | Int(jpeg[position + 3]))
    }
    return position + 2 + (Int(jpeg[position + 2]) << 8 | Int(jpeg[position + 3]))
  }
}
