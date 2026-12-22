import CoreGraphics
import Foundation
import Testing

@testable import NyxDesignSystem

/// The photo editor's bitmap work and crop maths (A13).
@Suite("PhotoEditor")
@MainActor
struct PhotoEditorTests {
  /// A `width` x `height` photo of noise: every pixel its own pseudo-random colour, so any detail
  /// left in it shows as variance.
  private static func noise(_ width: Int, _ height: Int) -> CGImage {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for index in stride(from: 0, to: bytes.count, by: 4) {
      for channel in 0..<3 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes[index + channel] = UInt8(truncatingIfNeeded: state >> 33)
      }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  /// The red, green and blue of every pixel of `image`, row by row.
  private static func pixels(_ image: CGImage) -> [[UInt8]] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
      data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return stride(from: 0, to: bytes.count, by: 4).map { Array(bytes[$0..<$0 + 3]) }
  }

  private static func variance(_ values: [Double]) -> Double {
    let mean = values.reduce(0, +) / Double(values.count)
    return values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)
  }

  // MARK: - Blur

  @Test("should leave no detail inside the blurred stroke, and the rest of the photo alone")
  func blurIsDestructive() throws {
    // Given a photo of noise and a stroke across its middle
    let photo = Self.noise(240, 240)
    let block = EditorBitmap.blurBlock(width: 240, height: 240, brushRadius: 30)
    let stroke = EditorStroke(
      points: [CGPoint(x: 40, y: 120), CGPoint(x: 200, y: 120)], width: 60)

    // When it is blurred
    let pixelated = try #require(EditorBitmap.pixelated(photo, block: block))
    let blurred = try #require(EditorBitmap.blurred(photo, pixelated: pixelated, stroke: stroke))

    // Then a row of the stroke's middle has next to no variance left, against the noise's
    let before = Self.pixels(photo)
    let after = Self.pixels(blurred)
    let row = 120 * 240
    let inside = (80..<160).map { Double(after[row + $0][0]) }
    let original = (80..<160).map { Double(before[row + $0][0]) }
    #expect(Self.variance(original) > 1_000)
    #expect(Self.variance(inside) < Self.variance(original) / 10)
    // ...every pixel of a block is the same colour, so the detail is gone, not covered
    let blockStart = (120 / block) * block
    let cell = (0..<20).flatMap { column in
      (0..<20).map { after[(blockStart + $0) * 240 + 90 + column][1] }
    }
    #expect(Set(cell).count <= 2)
    // ...and a pixel far from the stroke is as it was
    #expect(after[10 * 240 + 10] == before[10 * 240 + 10])
  }

  @Test("should not keep the pixels a blur replaced anywhere in the bitmap it gives back")
  func blurLeavesNoOverlay() throws {
    let photo = Self.noise(96, 96)
    let pixelated = try #require(EditorBitmap.pixelated(photo, block: 16))
    let blurred = try #require(
      EditorBitmap.blurred(
        photo, pixelated: pixelated,
        stroke: EditorStroke(points: [CGPoint(x: 48, y: 48)], width: 48)))

    // The picture is one plain bitmap of the photo's size: nothing is layered on it
    #expect((blurred.width, blurred.height) == (96, 96))
    #expect(blurred.alphaInfo == .noneSkipLast)
    #expect(Self.pixels(blurred) != Self.pixels(photo))
  }

  // MARK: - The model

  @Test("should undo a blur to the pixels from before it, and offer undo only with history")
  func undoRestoresPixels() throws {
    let photo = Self.noise(120, 120)
    let model = PhotoEditorModel(image: photo)
    #expect(!model.canUndo)
    model.select(.blur)

    model.beginStroke(at: CGPoint(x: 20, y: 60))
    model.extendStroke(to: CGPoint(x: 100, y: 60))
    model.endStroke()

    #expect(model.canUndo)
    #expect(Self.pixels(model.image) != Self.pixels(photo))
    model.undo()
    #expect(Self.pixels(model.image) == Self.pixels(photo))
    #expect(!model.canUndo)
  }

  @Test("should cut the photo to the crop frame when done, and turn the frame with a rotation")
  func cropsOnFinish() throws {
    let model = PhotoEditorModel(image: Self.noise(200, 100))

    model.beginCropDrag(at: CGPoint(x: 0, y: 0), reach: 20)
    model.dragCrop(to: CGPoint(x: 50, y: 20))
    model.endCropDrag()
    model.rotate()

    // A quarter turn clockwise: the photo is 100 x 200, the frame 80 x 150 at its top left
    #expect((model.image.width, model.image.height) == (100, 200))
    #expect(model.cropRect == CGRect(x: 0, y: 50, width: 80, height: 150))
    let done = try #require(model.finish())
    #expect((done.width, done.height) == (80, 150))
  }

  @Test("should move only the corner a finger lands near, and stop when it lifts")
  func dragsOnlyANearCorner() {
    let model = PhotoEditorModel(image: Self.noise(200, 100))

    model.beginCropDrag(at: CGPoint(x: 100, y: 50), reach: 20)
    model.dragCrop(to: CGPoint(x: 60, y: 30))
    #expect(model.cropRect == CGRect(x: 0, y: 0, width: 200, height: 100))

    model.beginCropDrag(at: CGPoint(x: 195, y: 96), reach: 20)
    model.dragCrop(to: CGPoint(x: 150, y: 60))
    model.endCropDrag()
    model.dragCrop(to: CGPoint(x: 100, y: 30))
    #expect(model.cropRect == CGRect(x: 0, y: 0, width: 150, height: 60))
  }

  // MARK: - Crop maths

  @Test(
    "should keep the opposite corner, the bounds and the least size when a corner moves",
    arguments: [
      // corner, dragged to, expected
      (CropCorner.topLeading, CGPoint(x: 20, y: 10), CGRect(x: 20, y: 10, width: 180, height: 90)),
      (
        CropCorner.bottomTrailing, CGPoint(x: 150, y: 60),
        CGRect(x: 0, y: 0, width: 150, height: 60)
      ),
      (CropCorner.topLeading, CGPoint(x: -30, y: -5), CGRect(x: 0, y: 0, width: 200, height: 100)),
      (
        CropCorner.bottomTrailing, CGPoint(x: 900, y: 900),
        CGRect(x: 0, y: 0, width: 200, height: 100)
      ),
      (
        CropCorner.topTrailing, CGPoint(x: 5, y: 95),
        CGRect(x: 0, y: 100 - CropMath.minSide, width: CropMath.minSide, height: CropMath.minSide)
      ),
      (
        CropCorner.bottomLeading, CGPoint(x: 190, y: 1),
        CGRect(x: 200 - CropMath.minSide, y: 0, width: CropMath.minSide, height: CropMath.minSide)
      ),
    ])
  func movesCorner(corner: CropCorner, point: CGPoint, expected: CGRect) {
    let whole = CGRect(x: 0, y: 0, width: 200, height: 100)

    let moved = CropMath.moved(whole, corner: corner, to: point, within: whole)
    #expect(
      abs(moved.minX - expected.minX) < 1e-9 && abs(moved.minY - expected.minY) < 1e-9
        && abs(moved.width - expected.width) < 1e-9 && abs(moved.height - expected.height) < 1e-9)
  }

  @Test("should map between the view and the photo's pixels")
  func mapsViewToPhoto() {
    let photo = CGSize(width: 400, height: 200)
    let fit = CropMath.fit(photo, in: CGSize(width: 200, height: 300))

    #expect(fit == CGRect(x: 0, y: 100, width: 200, height: 100))
    #expect(
      CropMath.photoPoint(CGPoint(x: 100, y: 150), fit: fit, photo: photo)
        == CGPoint(x: 200, y: 100))
    // A touch outside the photo is held at its edge
    #expect(
      CropMath.photoPoint(CGPoint(x: -20, y: 400), fit: fit, photo: photo) == CGPoint(x: 0, y: 200))
    #expect(
      CropMath.viewRect(CGRect(x: 200, y: 100, width: 200, height: 100), fit: fit, photo: photo)
        == CGRect(x: 100, y: 150, width: 100, height: 50))
  }
}
