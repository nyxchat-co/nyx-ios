import Foundation
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// What a picture's header says of the size it is shown at: nyx-android's `imageSize` of
/// `ContentResolverAttachmentSources`. Only the header is read, the orientation applied, so a
/// bubble has its shape before the item is prepared.
@Suite
struct MediaHeadersTests {
  private typealias Color = TestImages.Color

  @Test("should read the width and height of a picture as stored")
  func upright() throws {
    let jpeg = Data(TestImages.encode(TestImages.cornered(64, 48, Color.blue, Color.red), .jpeg))

    let size = try #require(MediaHeaders.imageSize(of: jpeg))
    #expect(size.width == 64)
    #expect(size.height == 48)
  }

  @Test("should swap the sides of a picture its orientation shows turned a quarter")
  func turnedByOrientation() throws {
    let jpeg = Data(
      TestImages.cameraJpeg(
        TestImages.cornered(64, 48, Color.blue, Color.red), TestImages.orientationRotate90))

    let size = try #require(MediaHeaders.imageSize(of: jpeg))
    #expect(size.width == 48)
    #expect(size.height == 64)
  }

  @Test("should read a file's header from its path")
  func fromAFile() throws {
    let folder = TemporaryFolder()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let file = folder.url.appending(path: "p.png")
    try Data(TestImages.encode(TestImages.cornered(30, 90, Color.blue, Color.red), .png)).write(
      to: file)

    let size = try #require(MediaHeaders.imageSize(at: file))
    #expect(size.width == 30)
    #expect(size.height == 90)
  }

  @Test("should say nothing of bytes that are no picture, or a file that is not there")
  func unreadable() {
    #expect(MediaHeaders.imageSize(of: Data("not a picture".utf8)) == nil)
    #expect(MediaHeaders.imageSize(of: Data()) == nil)
    #expect(
      MediaHeaders.imageSize(at: URL(filePath: "/nonexistent/\(UUID().uuidString).jpg")) == nil)
  }

  @Test("should take no size with a side that is not positive")
  func nonPositive() {
    #expect(ShownSize(width: 0, height: 10) == nil)
    #expect(ShownSize(width: 10, height: -1) == nil)
    #expect(ShownSize(width: 10, height: 10) != nil)
  }
}
