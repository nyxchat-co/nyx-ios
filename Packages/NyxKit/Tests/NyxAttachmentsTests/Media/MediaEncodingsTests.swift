import NyxDomain
import Testing

@testable import NyxAttachments

/// `MediaEncodings` (`docs/protocols/attachments.md`, "On the device"): what each media quality
/// means to the encoders. Standard is what the app always did; HD is a longer edge, a finer JPEG
/// and a higher video bitrate ceiling. The port of nyx-android's `MediaEncodingsTest`.
@Suite
struct MediaEncodingsTests {
  @Test("should map standard to the pipeline the app always had")
  func standard() {
    #expect(
      MediaEncodings.photo(.standard) == MediaEncodings.Photo(maxLongEdge: 2_560, jpegQuality: 82))
    #expect(
      MediaEncodings.video(.standard)
        == MediaEncodings.Video(maxLongEdge: 1_280, maxBitRate: 3_000_000))
  }

  @Test(
    "should map HD to a 3 840 px photo at JPEG quality 92 and a 1 920 px video up to 6 Mbit per second"
  )
  func hd() {
    #expect(
      MediaEncodings.photo(.hd) == MediaEncodings.Photo(maxLongEdge: 3_840, jpegQuality: 92))
    #expect(
      MediaEncodings.video(.hd) == MediaEncodings.Video(maxLongEdge: 1_920, maxBitRate: 6_000_000))
  }

  @Test("should make HD larger and finer than standard on every parameter, and never lossless")
  func hdIsFiner() {
    let standardPhoto = MediaEncodings.photo(.standard)
    let hdPhoto = MediaEncodings.photo(.hd)
    #expect(hdPhoto.maxLongEdge > standardPhoto.maxLongEdge)
    #expect(hdPhoto.jpegQuality > standardPhoto.jpegQuality)
    // Quality 100 is still a re-encode, but the level stays a lossy one
    #expect(hdPhoto.jpegQuality < 100)
    let standardVideo = MediaEncodings.video(.standard)
    let hdVideo = MediaEncodings.video(.hd)
    #expect(hdVideo.maxLongEdge > standardVideo.maxLongEdge)
    #expect(hdVideo.maxBitRate > standardVideo.maxBitRate)
  }

  @Test("should have a mapping for every level, and Standard as the default one")
  func everyLevelIsMapped() {
    #expect(MediaQuality.default == .standard)
    #expect(MediaQuality.allCases.count == 2)
    #expect(Set(MediaQuality.allCases.map { MediaEncodings.photo($0) }).count == 2)
  }

  @Test("should keep the HD photo edge the one the camera frame is sampled down to")
  func hdPhotoEdge() {
    #expect(MediaEncodings.photo(.hd).maxLongEdge == MediaEncodings.hdPhotoLongEdge)
    #expect(MediaEncodings.video(.hd).maxLongEdge == MediaEncodings.hdVideoLongEdge)
  }
}
