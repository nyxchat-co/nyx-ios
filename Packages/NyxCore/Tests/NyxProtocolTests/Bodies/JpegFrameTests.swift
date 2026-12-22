import Testing

@testable import NyxProtocol

/// `JpegFrame.read`: the JPEG header cases of nyx-android's `MediaSnifferTest`, under their test
/// names.
struct JpegFrameTests {
  @Test("should read the frame size of a baseline JPEG")
  func readsABaselineFrame() {
    let frame = JpegFrame.read(TestJpeg.header(width: 128, height: 96))

    #expect(frame == JpegFrame(width: 128, height: 96, isBaseline: true))
  }

  @Test("should report a progressive JPEG as not baseline")
  func reportsProgressiveAsNotBaseline() {
    #expect(
      JpegFrame.read(TestJpeg.header(width: 64, height: 64, sofMarker: 0xC2))
        == JpegFrame(width: 64, height: 64, isBaseline: false)
    )
  }

  @Test("should find no frame in a damaged or frameless JPEG")
  func findsNoFrameInDamagedJpegs() throws {
    let good = TestJpeg.header(width: 10, height: 10)
    let sof = try #require(
      (0..<(good.count - 1)).first { good[$0] == 0xFF && good[$0 + 1] == 0xC0 }
    )

    #expect(JpegFrame.read([]) == nil)
    #expect(JpegFrame.read(Array("<svg>".utf8)) == nil)
    #expect(JpegFrame.read(Array(good.prefix(sof + 4))) == nil)
    #expect(JpegFrame.read(TestJpeg.header(width: 10, height: 10, withFrame: false)) == nil)
    #expect(JpegFrame.read([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x01]) == nil)
    #expect(JpegFrame.read([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF]) == nil)
    #expect(JpegFrame.read([0xFF, 0xD8, 0xFF, 0xD9]) == nil)
  }

  @Test("skips fill bytes, TEM and restart markers before the frame")
  func skipsMarkersWithoutALength() {
    let frame: [UInt8] = [0xFF, 0xC0, 0x00, 0x0B, 8, 0x00, 0x20, 0x00, 0x30, 1, 1, 0x11, 0]
    let bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xFF, 0x01, 0xFF, 0xD3] + frame

    #expect(JpegFrame.read(bytes) == JpegFrame(width: 48, height: 32, isBaseline: true))
  }

  @Test("reads DHT, JPG and DAC as segments, not frames", arguments: [0xC4, 0xC8, 0xCC] as [UInt8])
  func skipsTablesInTheFrameRange(marker: UInt8) {
    let table: [UInt8] = [0xFF, marker, 0x00, 0x0B, 8, 0x00, 0x05, 0x00, 0x05, 1, 1, 0x11, 0]
    let bytes: [UInt8] =
      [0xFF, 0xD8] + table + [0xFF, 0xC1, 0x00, 0x08, 8, 0x00, 0x02, 0x00, 0x03, 1]

    #expect(JpegFrame.read(bytes) == JpegFrame(width: 3, height: 2, isBaseline: false))
  }
}
