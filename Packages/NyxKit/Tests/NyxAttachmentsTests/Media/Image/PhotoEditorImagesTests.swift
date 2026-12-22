import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `PhotoEditorImages` (A13): a pending photo is opened for the editor through the preparer's own
/// decode, at a capped size, and the edited bitmap leaves as a JPEG with nothing of the original's
/// metadata in it.
@Suite("PhotoEditorImages")
struct PhotoEditorImagesTests {
  private typealias Color = TestImages.Color

  private static let photo = "content://media/picker/0/1"

  private func editor(holding bytes: [UInt8]) -> PhotoEditorImages {
    let sources = FakeAttachmentSources()
    sources.add(Self.photo, bytes, mediaType: "image/jpeg", name: "IMG_0001.jpg")
    return PhotoEditorImages(sources: sources)
  }

  @Test("should write no EXIF, GPS or comment after the original's were opened and edited")
  func exportCarriesNoMetadata() async throws {
    // Given a camera JPEG with EXIF, a GPS position, a comment and a thumbnail
    let source = TestImages.cameraJpeg(
      TestImages.cornered(64, 48, Color.blue, Color.red), TestImages.orientationRotate90)
    #expect(ImageChecks.properties(source)[kCGImagePropertyGPSDictionary] != nil)
    let editor = editor(holding: source)

    // When it is opened and written again
    let opened = try #require(await editor.open(sourceUri: Self.photo))
    let exported = try #require(await editor.encode(opened))

    // Then the picture is upright and the bytes hold no metadata at all
    #expect((opened.width, opened.height) == (48, 64))
    let bytes = [UInt8](exported)
    #expect(ContainerMetadataGuard.checkImage(bytes) == .clean)
    let written = ImageChecks.properties(bytes)
    #expect(written[kCGImagePropertyGPSDictionary] == nil)
    #expect(written[kCGImagePropertyExifDictionary] == nil)
    #expect(written[kCGImagePropertyOrientation] == nil)
    #expect(!ImageChecks.contains(bytes, TestImages.userComment))
    let markers = TestImages.jpegMarkersBeforeScan(bytes)
    #expect(markers.allSatisfy { !(0xE1...0xEF).contains($0) && $0 != 0xFE }, "markers \(markers)")
  }

  @Test("should bring a large photo down to the working size")
  func capsWorkingSize() async throws {
    let source = TestImages.encode(
      TestImages.cornered(3_000, 2_000, Color.blue, Color.red), .jpeg, quality: 90)

    let opened = try #require(await editor(holding: source).open(sourceUri: Self.photo))

    #expect(max(opened.width, opened.height) == PhotoEditorImages.workingLongEdge)
    #expect(opened.width > opened.height)
  }

  @Test("should not open what is gone or is not a photo")
  func refusesWhatCannotBeEdited() async {
    let editor = editor(holding: Array("not an image".utf8))

    #expect(await editor.open(sourceUri: Self.photo) == nil)
    #expect(await editor.open(sourceUri: "content://media/picker/0/2") == nil)
  }
}
