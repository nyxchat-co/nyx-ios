import CoreGraphics
import Foundation

/// One finger stroke on the photo, in the photo's own pixels with the origin at the top left.
struct EditorStroke: Equatable {
  var points: [CGPoint]
  var width: CGFloat
}

/// The pixel work of the photo editor (A13): every function takes a bitmap and gives a new one, so
/// the editor's undo is a list of bitmaps and nothing is edited in place. All bitmaps are 8-bit
/// sRGB with no alpha. A bitmap given back never shares memory with the one it was made from, so
/// what a crop cut off, or a blur hid, is not held behind it.
enum EditorBitmap {
  /// The least a blur's block is, in pixels.
  static let minBlurBlock = 12

  /// The block of a blur with a brush of `brushRadius` pixels on an image of `width` by `height`:
  /// as wide as the brush's radius, and at least a 24th of the long edge, so a thin brush hides
  /// as much as a thick one does. The rule is Android's.
  static func blurBlock(width: Int, height: Int, brushRadius: CGFloat) -> Int {
    max(minBlurBlock, Int(max(brushRadius, CGFloat(max(width, height) / 24)).rounded()))
  }

  /// `image` turned a quarter turn clockwise.
  static func rotatedClockwise(_ image: CGImage) -> CGImage? {
    let width = image.width
    let height = image.height
    guard let context = makeContext(width: height, height: width) else { return nil }
    // Clockwise as shown is a negative angle in Core Graphics' space, whose rows count up
    context.translateBy(x: CGFloat(height) / 2, y: CGFloat(width) / 2)
    context.rotate(by: -.pi / 2)
    context.draw(
      image,
      in: CGRect(
        x: -CGFloat(width) / 2, y: -CGFloat(height) / 2, width: CGFloat(width),
        height: CGFloat(height)))
    return context.makeImage()
  }

  /// The part of `image` inside `rect`, in pixels from the top left, as a bitmap of its own.
  static func cropped(_ image: CGImage, to rect: CGRect) -> CGImage? {
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let inside = rect.integral.intersection(bounds)
    guard inside.width >= 1, inside.height >= 1, let part = image.cropping(to: inside) else {
      return nil
    }
    guard let context = makeContext(width: part.width, height: part.height) else { return nil }
    context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
    return context.makeImage()
  }

  /// `image` with `stroke` drawn over it in `color`, round at both ends.
  static func drawn(_ image: CGImage, stroke: EditorStroke, color: CGColor) -> CGImage? {
    guard let context = makeContext(copying: image) else { return nil }
    context.setStrokeColor(color)
    context.setFillColor(color)
    context.setLineWidth(stroke.width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    let path = Self.path(of: stroke, height: image.height)
    if stroke.points.count == 1 {
      context.fillEllipse(in: dot(of: stroke, height: image.height))
    } else {
      context.addPath(path)
      context.strokePath()
    }
    return context.makeImage()
  }

  /// `image` with a pixelated copy of itself laid under `stroke`: the pixels it covers are
  /// replaced by the average of their block, so nothing finer than a block is left in them.
  /// `pixelated` is `pixelated(_:)` of the same image, which a whole stroke reuses.
  static func blurred(_ image: CGImage, pixelated: CGImage, stroke: EditorStroke) -> CGImage? {
    guard let context = makeContext(copying: image) else { return nil }
    let path = Self.path(of: stroke, height: image.height)
    context.saveGState()
    if stroke.points.count == 1 {
      context.addEllipse(in: dot(of: stroke, height: image.height))
    } else {
      context.addPath(
        path.copy(
          strokingWithWidth: stroke.width, lineCap: .round, lineJoin: .round, miterLimit: 1))
    }
    context.clip()
    context.draw(pixelated, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    context.restoreGState()
    return context.makeImage()
  }

  /// `image` with each block of `block` by `block` pixels, from the top left, set to the average
  /// of the block. The blocks at the right and bottom edges are the smaller ones that fit.
  static func pixelated(_ image: CGImage, block: Int) -> CGImage? {
    guard block > 1, let context = makeContext(copying: image), let data = context.data else {
      return nil
    }
    let width = image.width
    let height = image.height
    let rowBytes = context.bytesPerRow
    let pixels = data.bindMemory(to: UInt8.self, capacity: rowBytes * height)
    var top = 0
    while top < height {
      let rows = min(block, height - top)
      var left = 0
      while left < width {
        let columns = min(block, width - left)
        var red = 0
        var green = 0
        var blue = 0
        for row in top..<top + rows {
          let start = row * rowBytes + left * 4
          for column in 0..<columns {
            red += Int(pixels[start + column * 4])
            green += Int(pixels[start + column * 4 + 1])
            blue += Int(pixels[start + column * 4 + 2])
          }
        }
        let count = rows * columns
        let average = (UInt8(red / count), UInt8(green / count), UInt8(blue / count))
        for row in top..<top + rows {
          let start = row * rowBytes + left * 4
          for column in 0..<columns {
            pixels[start + column * 4] = average.0
            pixels[start + column * 4 + 1] = average.1
            pixels[start + column * 4 + 2] = average.2
          }
        }
        left += block
      }
      top += block
    }
    return context.makeImage()
  }

  /// The stroke as a path in Core Graphics' space, whose rows count up: the photo's rows count
  /// down, so each point is turned over.
  private static func path(of stroke: EditorStroke, height: Int) -> CGMutablePath {
    let path = CGMutablePath()
    for (index, point) in stroke.points.enumerated() {
      let flipped = CGPoint(x: point.x, y: CGFloat(height) - point.y)
      if index == 0 { path.move(to: flipped) } else { path.addLine(to: flipped) }
    }
    return path
  }

  /// A one-point stroke is a dot as wide as the stroke, where the point is.
  private static func dot(of stroke: EditorStroke, height: Int) -> CGRect {
    let point = stroke.points[0]
    let radius = stroke.width / 2
    return CGRect(
      x: point.x - radius, y: CGFloat(height) - point.y - radius, width: stroke.width,
      height: stroke.width)
  }

  private static func makeContext(width: Int, height: Int) -> CGContext? {
    guard width > 0, height > 0, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
      return nil
    }
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    context?.interpolationQuality = .high
    return context
  }

  /// A context that holds `image`, to be drawn on.
  private static func makeContext(copying image: CGImage) -> CGContext? {
    guard let context = makeContext(width: image.width, height: image.height) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context
  }
}
