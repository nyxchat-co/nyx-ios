import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `AttachmentImageDecoder` (`docs/protocols/attachments.md`, "On the device") against a stand-in
/// for `HardenedImageDecoder`: what it hands over (the bytes, the kind, the box of the request's
/// size), what it makes of the answer, that it refuses no bytes itself (every check on them is the
/// hardened decoder's), and that a request whose turn comes once the session is not usable sends
/// none. The port of nyx-android's `IsolatedImageDecoderDecoderTest`, case for case; its case of a
/// source Coil made is not portable, as the iOS loader takes attachment references only
/// (docs/parity.md, Attachments).
@Suite("AttachmentImageDecoder", .timeLimit(.minutes(1)))
struct AttachmentImageDecoderTests {
  /// One decode the stand-in was asked for.
  struct Call: Sendable {
    let bytes: [UInt8]
    let format: ImageFormat
    let kind: DecodeKind
    let width: Int
    let height: Int
  }

  /// The stand-in's calls and answers, and what the session check answers.
  final class StandIn: Sendable {
    private struct State {
      var calls: [Call] = []
      /// By default an image that fills the box's width at half its height.
      var answer: @Sendable (Call) -> DecodeResult = { call in
        .decoded(TestBitmap(width: call.width, height: call.height / 2).cgImage())
      }
      var usable = true
      /// Runs when the stand-in takes a request, before it opens the stream: the wait for its turn.
      var waitForTurn: @Sendable () -> Void = {}
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var calls: [Call] { state.withLock { $0.calls } }

    var usable: Bool {
      get { state.withLock { $0.usable } }
      set { state.withLock { $0.usable = newValue } }
    }

    func answer(_ answer: @escaping @Sendable (Call) -> DecodeResult) {
      state.withLock { $0.answer = answer }
    }

    func waitForTurn(_ wait: @escaping @Sendable () -> Void) {
      state.withLock { $0.waitForTurn = wait }
    }

    func decode(_ source: ImageSource, _ kind: DecodeKind, _ width: Int, _ height: Int) throws
      -> DecodeResult
    {
      state.withLock { $0.waitForTurn }()
      let call = Call(
        bytes: try readAll(source.open()), format: source.format, kind: kind, width: width,
        height: height)
      let answer = state.withLock { state in
        state.calls.append(call)
        return state.answer
      }
      return answer(call)
    }
  }

  private static let displayLongSide = 2_556

  private let standIn = StandIn()

  private var decoder: AttachmentImageDecoder {
    let standIn = standIn
    return AttachmentImageDecoder(
      sessionUsable: { standIn.usable },
      hardenedDecode: { try standIn.decode($0, $1, $2, $3) },
      displayLongSide: Self.displayLongSide)
  }

  private func decode(
    _ bytes: [UInt8], _ kind: DecodeKind, _ format: ImageFormat, width: Int?, height: Int?
  ) async throws -> DecodedAttachmentImage {
    let fetched = FetchedImage(
      kind: kind, source: .sniffed(format) { DataByteSource(Data(bytes)) })
    return try await decoder.decode(fetched, width: width, height: height)
  }

  private func failure(
    _ bytes: [UInt8], _ kind: DecodeKind, _ format: ImageFormat, width: Int?, height: Int?
  ) async -> AttachmentViewError? {
    do {
      _ = try await decode(bytes, kind, format, width: width, height: height)
      return nil
    } catch {
      return error as? AttachmentViewError
    }
  }

  @Test(
    "an attachment image goes to the isolated decoder with the request's size and comes back as a bitmap"
  )
  func handsOver() async throws {
    // Given
    let bytes = TestJpeg.header(width: 640, height: 480)
    let decoded = TestBitmap(width: 320, height: 240).cgImage()
    standIn.answer { _ in .decoded(decoded) }

    // When
    let result = try await decode(bytes, .image, .jpeg, width: 320, height: 240)

    // Then
    let call = try #require(standIn.calls.only)
    #expect(call.bytes == bytes)
    #expect(call.format == .jpeg)
    #expect(call.kind == .image)
    #expect(call.width == 320 && call.height == 240)
    #expect(result.image === decoded)
    #expect(result.isSampled, "a result that fills the box may be scaled down")
  }

  @Test("a result smaller than the box on both sides is the whole image")
  func wholeImage() async throws {
    standIn.answer { _ in .decoded(TestBitmap(width: 100, height: 50).cgImage()) }

    let result = try await decode(
      TestJpeg.header(width: 100, height: 50), .image, .jpeg, width: 320, height: 240)

    #expect(!result.isSampled)
  }

  @Test("a thumbnail goes as a thumbnail, a PNG one included, for the isolated decoder to judge")
  func pngThumbnail() async throws {
    // Given - a PNG thumbnail, which the hardened decoder refuses
    let bytes = TestPng.header(width: 16, height: 16)
    standIn.answer { _ in .failed(.refusedFormat) }

    // When
    let failure = await failure(bytes, .thumbnail, .png, width: 96, height: 96)

    // Then - handed over as it is, and the hardened decoder's answer is the request's
    let call = try #require(standIn.calls.only)
    #expect(call.bytes == bytes)
    #expect(call.kind == .thumbnail && call.format == .png)
    #expect(call.width == 96 && call.height == 96)
    #expect(failure?.reason == .undecodable)
    #expect(failure?.decodeFailure == .refusedFormat)
  }

  @Test("a link preview thumbnail goes as its own kind, within 256 px, and is a whole image")
  func linkPreviewThumbnail() async throws {
    let bytes = TestJpeg.header(width: 256, height: 128)
    standIn.answer { _ in .decoded(TestBitmap(width: 200, height: 100).cgImage()) }

    let result = try await decode(bytes, .linkPreview, .jpeg, width: nil, height: nil)
    _ = try await decode(bytes, .linkPreview, .jpeg, width: 1_000, height: 120)

    let calls = standIn.calls
    try #require(calls.count == 2)
    #expect(calls[0].kind == .linkPreview && calls[0].format == .jpeg)
    #expect(calls[0].bytes == bytes)
    // An undefined size is the cap of the kind, not the screen's long side
    #expect(calls[0].width == 256 && calls[0].height == 256)
    #expect(calls[1].width == 256 && calls[1].height == 120)
    #expect(!result.isSampled)
  }

  @Test("every failure of the isolated decoder fails the request with it")
  func everyFailure() async throws {
    for expected in DecodeFailure.allCases {
      standIn.answer { _ in .failed(expected) }

      let failure = await failure(
        TestJpeg.header(width: 8, height: 8), .image, .jpeg, width: 64, height: 64)

      #expect(failure?.decodeFailure == expected)
    }
  }

  @Test(
    "an undefined size is the screen's longer side for an image and the thumbnail cap for a thumbnail"
  )
  func undefinedSize() async throws {
    let longSide = Self.displayLongSide
    let bytes = TestJpeg.header(width: 8, height: 8)

    _ = try await decode(bytes, .image, .jpeg, width: nil, height: nil)
    _ = try await decode(bytes, .image, .jpeg, width: 200, height: nil)
    _ = try await decode(bytes, .thumbnail, .jpeg, width: nil, height: nil)

    #expect(
      standIn.calls.map { [$0.width, $0.height] } == [
        [longSide, longSide], [200, longSide], [128, 128],
      ])
  }

  @Test("a size beyond what the isolated decoder takes is brought within it")
  func sizeWithinCaps() async throws {
    let bytes = TestJpeg.header(width: 8, height: 8)

    _ = try await decode(bytes, .image, .jpeg, width: 40_000, height: 40_000)
    _ = try await decode(bytes, .image, .jpeg, width: 16_000, height: 8_000)
    _ = try await decode(bytes, .thumbnail, .jpeg, width: 1_000, height: 500)

    let calls = standIn.calls
    try #require(calls.count == 3)
    let (huge, wide, thumbnail) = (calls[0], calls[1], calls[2])
    #expect((1...16_384).contains(huge.width) && (1...16_384).contains(huge.height), "\(huge)")
    #expect(Int64(huge.width) * Int64(huge.height) <= 50_000_000, "\(huge)")
    #expect(Int64(wide.width) * Int64(wide.height) <= 50_000_000, "\(wide)")
    #expect(wide.width == 2 * wide.height, "\(wide)")
    #expect(thumbnail.width == 128 && thumbnail.height == 128)
  }

  @Test("a request whose turn comes once the session is not usable sends nothing")
  func sessionClosedAtTurn() async throws {
    // Given - the app lock passes while the request waits behind another decode
    let standIn = standIn
    standIn.waitForTurn { standIn.usable = false }

    // When
    let failure = await failure(
      TestJpeg.header(width: 8, height: 8), .image, .jpeg, width: 64, height: 64)

    // Then
    #expect(failure?.reason == .sessionClosed)
    #expect(standIn.calls.isEmpty)
  }
}

extension Array {
  /// The one element, or nil when there are none or more.
  fileprivate var only: Element? { count == 1 ? first : nil }
}
