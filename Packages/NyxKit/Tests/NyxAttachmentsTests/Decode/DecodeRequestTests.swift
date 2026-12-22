import Testing

@testable import NyxAttachments

/// `DecodeRequest` (`docs/protocols/attachments.md`, "On the device"): what a decode may be asked
/// for, and the size it gives. The portable cases of nyx-android's `DecoderProtocolTest`; its reply
/// header, its pipes and its parcel are the wire between two processes and have no counterpart in
/// one (docs/parity.md, Attachments).
@Suite("DecodeRequest")
struct DecodeRequestTests {
  private let request = DecodeRequest(
    kind: .image, format: .jpeg, targetWidth: 640, targetHeight: 480)

  @Test("a target outside the caps is a bad request, and a thumbnail is JPEG only")
  func caps() {
    #expect(request.problem() == nil)
    #expect(
      DecodeRequest(kind: .image, format: .png, targetWidth: 16_384, targetHeight: 3_000).problem()
        == nil)
    for bad in [
      DecodeRequest(kind: .image, format: .jpeg, targetWidth: 0, targetHeight: 10),
      DecodeRequest(kind: .image, format: .jpeg, targetWidth: 10, targetHeight: -1),
      DecodeRequest(kind: .image, format: .jpeg, targetWidth: 16_385, targetHeight: 10),
      DecodeRequest(kind: .image, format: .jpeg, targetWidth: 10_000, targetHeight: 5_001),
    ] {
      #expect(bad.problem() == .badRequest, "\(bad)")
    }
    #expect(
      DecodeRequest(kind: .thumbnail, format: .png, targetWidth: 64, targetHeight: 64).problem()
        == .refusedFormat)
  }

  @Test("a link preview picture is JPEG only, and its result is held to 256 px and 32 KiB")
  func linkPreviewCaps() {
    func request(_ format: ImageFormat, _ side: Int) -> DecodeRequest {
      DecodeRequest(kind: .linkPreview, format: format, targetWidth: side, targetHeight: side)
    }

    #expect(request(.jpeg, 256).problem() == nil)
    // A larger box is no bad request: the result is held to the cap of the kind
    #expect(request(.jpeg, 257).problem() == nil)
    #expect(request(.jpeg, 1_000).maxWidth == 256 && request(.jpeg, 1_000).maxHeight == 256)
    #expect(request(.jpeg, 0).problem() == .badRequest)
    #expect(request(.png, 256).problem() == .refusedFormat)
    #expect(DecodeKind.linkPreview.rawValue == "LINK_PREVIEW")
    #expect(DecodeKind.linkPreview.maxSide == DecodeLimits.linkPreviewMaxSide)
    #expect(DecodeKind.linkPreview.maxInputBytes == DecodeLimits.linkPreviewMaxBytes)
    #expect(DecodeLimits.linkPreviewMaxSide == 256)
    #expect(DecodeLimits.linkPreviewMaxBytes == 32_768)
  }

  @Test("the output fits the target, keeps the aspect ratio and never enlarges")
  func outputSize() {
    let box = DecodeRequest(kind: .image, format: .jpeg, targetWidth: 1_080, targetHeight: 1_920)

    #expect(box.outputSize(width: 800, height: 600) == PixelSize(width: 800, height: 600))
    #expect(box.outputSize(width: 2_560, height: 1_440) == PixelSize(width: 1_080, height: 607))
    #expect(box.outputSize(width: 1_440, height: 1_920) == PixelSize(width: 1_080, height: 1_440))
    #expect(box.outputSize(width: 1_000, height: 2_000) == PixelSize(width: 960, height: 1_920))
    #expect(box.outputSize(width: 16_384, height: 1) == PixelSize(width: 1_080, height: 1))
    #expect(box.outputSize(width: 1, height: 16_384) == PixelSize(width: 1, height: 1_920))
  }
}
