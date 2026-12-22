import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The attach sheet's reading of a pick before its row exists (`docs/protocols/attachments.md`, "On
/// the device"): a still image of any format the preparer re-encodes is a still image, an animated
/// GIF, WebP or PNG is animated, an MP4 or QuickTime file or a pick the provider types as a video
/// is a video, and anything else, a source that cannot be read included, is something else, which
/// the sheet still sends as an image for the preparer to decide. The provider's name and size ride
/// along for the composer's chip, and a video's length is the transcoder's probe's. The port of
/// nyx-android's `PickedSourceInspectorTest`, case for case.
///
/// The images come from `TestImages`, as Android's from its `TestImages`; a WebP is a lossless
/// one (`TestWebp`), where Android encodes a lossy one. The MP4 and QuickTime files are their
/// `ftyp` and an `mdat`, all the bytes the sniffer reads.
@Suite(.timeLimit(.minutes(1)))
struct PickedSourceInspectorTests {
  static let source =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000012345"

  let sources = FakeAttachmentSources()
  let probe = FakeVideoLengthProbe()

  private func inspector() -> PickedSourceInspector {
    PickedSourceInspector(sources: sources, probe: probe)
  }

  /// An ISO base media box: its size, its type and `payload`.
  private static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
    let size = UInt32(8 + payload.count)
    return [
      UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF),
    ]
      + Array(type.utf8) + payload
  }

  /// `count` bytes of a seeded generator: Kotlin's `Random(seed).nextBytes(count)` in kind.
  private static func randomBytes(_ count: Int, seed: UInt64) -> [UInt8] {
    var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    return (0..<count).map { _ in
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return UInt8(truncatingIfNeeded: state)
    }
  }

  @Test("should read a JPEG as a still image, with the size and name the provider says")
  func jpeg() async throws {
    let jpeg = TestImages.cameraJpeg(
      TestImages.cornered(64, 48, TestImages.Color.blue, TestImages.Color.red),
      TestImages.orientationRotate90)
    sources.add(Self.source, jpeg, mediaType: "image/jpeg", name: "photo.jpg")

    #expect(
      try await inspector().inspect(uri: Self.source)
        == PickedSource(kind: .stillImage, size: Int64(jpeg.count), displayName: "photo.jpg"))
  }

  @Test("should read a PNG, a still GIF and a still WebP as still images")
  func stillImages() async throws {
    let still = TestImages.cornered(
      16, 16, TestImages.Color.blue, TestImages.Color.red, cornerSize: 4)
    sources.add(
      "\(Self.source)/png", TestImages.encode(still, .png), mediaType: "image/png", name: "a.png")
    sources.add(
      "\(Self.source)/gif", TestImages.gif(16, 16, frames: 1), mediaType: "image/gif", name: "a.gif"
    )
    sources.add(
      "\(Self.source)/webp", TestImages.encode(still, .webp), mediaType: "image/webp",
      name: "a.webp")

    let inspector = inspector()
    for uri in ["\(Self.source)/png", "\(Self.source)/gif", "\(Self.source)/webp"] {
      #expect(try await inspector.inspect(uri: uri).kind == .stillImage, "\(uri)")
    }
  }

  @Test("should read an animated GIF, WebP and PNG as animated")
  func animatedImages() async throws {
    let picture = TestImages.cornered(
      16, 16, TestImages.Color.blue, TestImages.Color.red, cornerSize: 4)
    let still = TestImages.encode(picture, .webp)
    let png = TestImages.encode(picture, .png)
    sources.add(
      "\(Self.source)/gif", TestImages.gif(16, 16, frames: 2), mediaType: "image/gif",
      name: "dance.gif")
    sources.add(
      "\(Self.source)/webp", TestImages.animatedWebp(still, 16, 16), mediaType: "image/webp",
      name: "dance.webp")
    sources.add(
      "\(Self.source)/apng",
      TestImages.withChunkAfterIhdr(png, "acTL", [UInt8](repeating: 0, count: 8)),
      mediaType: "image/png", name: "dance.png")

    let inspector = inspector()
    for uri in ["\(Self.source)/gif", "\(Self.source)/webp", "\(Self.source)/apng"] {
      #expect(try await inspector.inspect(uri: uri).kind == .animatedImage, "\(uri)")
    }
  }

  @Test("should find a second GIF frame past the sniffer's head")
  func secondFramePastHead() async throws {
    // A frame of many pixels, so the second image descriptor lies well past 4 096 bytes
    let gif = TestImages.gif(160, 120, frames: 2)
    #expect(gif.count > 2 * MediaSniffer.headSize)
    sources.add(Self.source, gif, mediaType: "image/gif", name: "big.gif")

    #expect(try await inspector().inspect(uri: Self.source).kind == .animatedImage)
  }

  @Test("should read a PDF and random bytes as something else, reading no further than the head")
  func otherFiles() async throws {
    let watched = OSAllocatedUnfairLock(initialState: [Int]())
    sources.onOpen { _, source in
      TotalReportingSource(source) { total in watched.withLock { $0.append(total) } }
    }
    sources.add(
      "\(Self.source)/pdf", Array("%PDF-1.7\n".utf8) + Self.randomBytes(100_000, seed: 3),
      mediaType: "application/pdf", name: "scan.pdf")
    sources.add("\(Self.source)/bin", Self.randomBytes(100_000, seed: 5), mediaType: nil, name: nil)

    let inspector = inspector()
    #expect(try await inspector.inspect(uri: "\(Self.source)/pdf").kind == .other)
    #expect(try await inspector.inspect(uri: "\(Self.source)/bin").kind == .other)
    let totals = watched.withLock { $0 }
    #expect(!totals.isEmpty)
    #expect(totals.allSatisfy { $0 <= 4_096 }, "nothing past the head was read")
  }

  @Test(
    "should read a source that is gone or fails to open as something else, with what the provider still says"
  )
  func goneOrFailing() async throws {
    // Never added: no grant, no description
    #expect(
      try await inspector().inspect(uri: "\(Self.source)/gone")
        == PickedSource(kind: .other, size: nil, displayName: nil))

    // Described but unreadable: the name stays for the chip, the kind says nothing was read
    sources.add(
      "\(Self.source)/failing", [UInt8](repeating: 0, count: 10), mediaType: "image/jpeg",
      name: "x.jpg", reportSize: false)
    sources.onOpen { _, _ in throw TestFailure("provider down") }
    #expect(
      try await inspector().inspect(uri: "\(Self.source)/failing")
        == PickedSource(kind: .other, size: nil, displayName: "x.jpg"))
  }

  @Test(
    "should read an MP4 and a QuickTime file as videos by their bytes, and a WebM by the provider's type"
  )
  func videos() async throws {
    let mp4 =
      Self.box("ftyp", Array("isom".utf8) + [0, 0, 2, 0] + Array("isommp41".utf8))
      + Self.box("mdat", [UInt8](repeating: 0, count: 64))
    let quickTime =
      Self.box("ftyp", Array("qt  ".utf8) + [UInt8](repeating: 0, count: 4) + Array("qt  ".utf8))
      + Self.box("mdat", [UInt8](repeating: 0, count: 64))
    sources.add("\(Self.source)/mp4", mp4, mediaType: "video/mp4", name: "PXL_1.mp4")
    sources.add("\(Self.source)/mov", quickTime, mediaType: nil, name: "IMG_1.MOV")
    sources.add(
      "\(Self.source)/webm", [0x1A, 0x45, 0xDF, 0xA3] + Self.randomBytes(1_000, seed: 7),
      mediaType: "video/webm", name: "clip.webm")

    let inspector = inspector()
    for uri in ["\(Self.source)/mp4", "\(Self.source)/mov", "\(Self.source)/webm"] {
      #expect(try await inspector.inspect(uri: uri).kind == .video, "\(uri)")
    }
    // Inspecting probes nothing: only the Photo Picker's videos are probed, by the classifier
    #expect(probe.probes.isEmpty)
  }

  @Test("should read an unreadable pick the provider types as a video as a video")
  func unreadableVideo() async throws {
    // A cloud video while offline: the preparer fails it as a video, never as a photo
    sources.add(
      Self.source, [UInt8](repeating: 0, count: 10), mediaType: "video/mp4", name: "VID_2.mp4",
      reportSize: false)
    sources.onOpen { _, _ in throw TestFailure("provider down") }

    #expect(try await inspector().inspect(uri: Self.source).kind == .video)
  }

  @Test(
    "should tell a video over 15 minutes by the transcoder's probe, and pass one it reads shorter or not at all"
  )
  func tooLongVideo() async throws {
    let inspector = inspector()

    probe.answer = .tooLong
    #expect(try await inspector.isTooLongVideo(uri: Self.source))

    probe.answer = .probed(durationMs: 899_999)
    #expect(!(try await inspector.isTooLongVideo(uri: Self.source)))

    // Unreadable: the preparer probes it again and refuses it there
    probe.answer = .failed
    #expect(!(try await inspector.isTooLongVideo(uri: Self.source)))
    #expect(probe.probes == [Self.source, Self.source, Self.source])
  }

  @Test("should keep the name out of a source's string form")
  func nameOutOfDescription() {
    let source = PickedSource(kind: .stillImage, size: 10, displayName: "holiday-with-grandma.jpg")

    #expect(!source.description.contains("grandma"))
    #expect(!String(reflecting: source).contains("grandma"))
    #expect(
      !SourceDescription(displayName: "holiday-with-grandma.jpg", mediaType: "image/jpeg", size: 10)
        .description.contains("grandma"))
  }

  @Test("hands a cancelled caller its cancellation from the probe")
  func cancelledProbe() async throws {
    let inspector = inspector()
    probe.answer = .tooLong

    let call = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await inspector.isTooLongVideo(uri: Self.source)
    }

    await #expect(throws: CancellationError.self) { try await call.value }
    #expect(probe.probes == [Self.source])
  }
}

/// Reports the running total of bytes read through it after each read: Android's `Counting`.
private final class TotalReportingSource: BlobByteSource {
  private let source: any BlobByteSource
  private let onTotal: (Int) -> Void
  private var total = 0

  init(_ source: any BlobByteSource, onTotal: @escaping (Int) -> Void) {
    self.source = source
    self.onTotal = onTotal
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let count = try source.read(into: buffer)
    if count > 0 {
      total += count
      onTotal(total)
    }
    return count
  }
}
