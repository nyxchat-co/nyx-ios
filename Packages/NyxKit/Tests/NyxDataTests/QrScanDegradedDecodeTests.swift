import CoreImage
import Foundation
import Testing
import Vision

@testable import NyxData

/// A contact code as a phone camera sees it on another phone's screen: few pixels a module, soft
/// edges and a flat contrast. Vision reads it as the scanner would, from frames in memory.
@Suite
struct QrScanDegradedDecodeTests {
  /// The shape and size of a contact code, with made-up key material.
  private static let contact: String = {
    let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
    func key(_ length: Int) -> String {
      String((0..<length).map { alphabet[($0 * 7 + $0 / 5) % alphabet.count] })
    }
    return #"{"did":"did:peer:2.Ez6LS\#(key(404))","nonce":"9f86d081884c7d659a2feaa0c55ad015","#
      + #""name":"Test","rk":{"ik":"\#(key(43))","otk":"\#(key(43))","caps":3,"kh":"\#(key(43))"}}"#
  }()

  /// The simulator's Vision has no barcode detector that reads anything, a code at any size, so
  /// the test runs on a device and on the host's Vision only.
  private static let visionReadsCodes: Bool = {
    #if targetEnvironment(simulator)
      false
    #else
      true
    #endif
  }()

  @Test(
    "reads a contact code two or three pixels a module, blurred, at low contrast",
    .enabled(if: visionReadsCodes),
    arguments: [
      (pixelsPerModule: 2, blur: 0.0, contrast: 1.0),
      (pixelsPerModule: 2, blur: 0.0, contrast: 0.4),
      (pixelsPerModule: 3, blur: 0.8, contrast: 0.45),
    ])
  func readsADegradedCode(pixelsPerModule: Int, blur: Double, contrast: Double) throws {
    let generator = QrCodeGenerator()
    let modules = try generator.generateQrCode(content: Self.contact, sizePixels: 0).width
    let code = try CIImage(
      cgImage: generator.generateQrCode(
        content: Self.contact, sizePixels: modules * pixelsPerModule))
    var frame = code
    if blur > 0 {
      frame = code.clampedToExtent().applyingGaussianBlur(sigma: blur).cropped(to: code.extent)
    }
    frame = frame.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: contrast])
    let image = try #require(CIContext().createCGImage(frame, from: code.extent))

    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image).perform([request])

    #expect(request.results?.first?.payloadStringValue == Self.contact)
  }
}
