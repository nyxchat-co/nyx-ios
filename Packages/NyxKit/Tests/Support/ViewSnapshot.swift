import SwiftUI
import UIKit

/// A SwiftUI view drawn on the simulator and read back pixel by pixel, for a test that asks what a
/// view really paints (a colour that is there, a name that is drawn) where `LayoutHost` asks only
/// where things stand.
@MainActor
public struct ViewSnapshot {
  public let width: Int
  public let height: Int
  /// Whether the renderer produced an image at all; a view it cannot draw leaves every pixel
  /// the background's.
  public let isDrawn: Bool
  private let pixels: [UInt8]

  /// Draws `content` over `background` in a box of `size` points, at one pixel to the point. The
  /// view is drawn dark, as the app is, so a view that paints nothing of its own reads as the
  /// background.
  public init(_ content: some View, size: CGSize, background: Color = .black) {
    let renderer = ImageRenderer(
      content: ZStack(alignment: .topLeading) {
        background
        content
      }
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .environment(\.colorScheme, .dark))
    renderer.scale = 1
    let image = renderer.cgImage

    isDrawn = image != nil
    width = Int(size.width)
    height = Int(size.height)
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    if let cgImage = image,
      let context = CGContext(
        data: &buffer, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    {
      context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    pixels = buffer
  }

  /// The colour of the pixel at (`x`, `y`), as 0xRRGGBB.
  public func rgb(x: Int, y: Int) -> UInt32 {
    let offset = (y * width + x) * 4
    return UInt32(pixels[offset]) << 16 | UInt32(pixels[offset + 1]) << 8
      | UInt32(pixels[offset + 2])
  }

  /// How many pixels of `region` (the whole image when nil) are within `tolerance` of `rgb` in
  /// each channel.
  public func count(
    near rgb: UInt32, tolerance: Int = 6, in region: CGRect? = nil
  ) -> Int {
    let area = region ?? CGRect(x: 0, y: 0, width: width, height: height)
    let minX = max(0, Int(area.minX))
    let maxX = min(width, Int(area.maxX))
    let minY = max(0, Int(area.minY))
    let maxY = min(height, Int(area.maxY))
    guard minX < maxX, minY < maxY else { return 0 }
    var matches = 0
    for y in minY..<maxY {
      for x in minX..<maxX {
        let pixel = self.rgb(x: x, y: y)
        let near = [16, 8, 0].allSatisfy { shift in
          abs(Int((pixel >> UInt32(shift)) & 0xFF) - Int((rgb >> UInt32(shift)) & 0xFF))
            <= tolerance
        }
        if near { matches += 1 }
      }
    }
    return matches
  }

  /// How many pixels of `region` differ from the background `rgb`, by more than `tolerance`.
  public func countNot(
    near rgb: UInt32, tolerance: Int = 6, in region: CGRect? = nil
  ) -> Int {
    let area = region ?? CGRect(x: 0, y: 0, width: width, height: height)
    let total = max(0, Int(area.width)) * max(0, Int(area.height))
    return total - count(near: rgb, tolerance: tolerance, in: region)
  }
}
