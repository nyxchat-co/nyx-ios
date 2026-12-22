import CoreGraphics

/// A corner of the crop frame.
enum CropCorner: CaseIterable {
  case topLeading
  case topTrailing
  case bottomLeading
  case bottomTrailing
}

/// The geometry of the crop tool (A13), apart from its views. Rects are in the photo's pixels with
/// the origin at the top left, except where a function says it maps to the screen.
enum CropMath {
  /// The least a side of the crop may be, in pixels of the photo.
  static let minSide: CGFloat = .ui(48)

  /// Where a photo of `photo` points sits inside a view of `container`, scaled to fit and centred.
  static func fit(_ photo: CGSize, in container: CGSize) -> CGRect {
    guard photo.width > 0, photo.height > 0, container.width > 0, container.height > 0 else {
      return .zero
    }
    let scale = min(container.width / photo.width, container.height / photo.height)
    let size = CGSize(width: photo.width * scale, height: photo.height * scale)
    return CGRect(
      x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
      width: size.width, height: size.height)
  }

  /// The point of the view `point` in the photo's pixels, held inside the photo. `fit` is where
  /// the photo is drawn.
  static func photoPoint(_ point: CGPoint, fit: CGRect, photo: CGSize) -> CGPoint {
    guard fit.width > 0, fit.height > 0 else { return .zero }
    let x = (point.x - fit.minX) / fit.width * photo.width
    let y = (point.y - fit.minY) / fit.height * photo.height
    return CGPoint(x: min(max(x, 0), photo.width), y: min(max(y, 0), photo.height))
  }

  /// `rect`, in the photo's pixels, as it is drawn in a view where the photo is at `fit`.
  static func viewRect(_ rect: CGRect, fit: CGRect, photo: CGSize) -> CGRect {
    guard photo.width > 0, photo.height > 0 else { return .zero }
    let scaleX = fit.width / photo.width
    let scaleY = fit.height / photo.height
    return CGRect(
      x: fit.minX + rect.minX * scaleX, y: fit.minY + rect.minY * scaleY,
      width: rect.width * scaleX, height: rect.height * scaleY)
  }

  /// The corner of `rect` the view point `point` is nearest to, if it is within `reach` of it.
  static func corner(
    at point: CGPoint, of rect: CGRect, reach: CGFloat
  ) -> CropCorner? {
    var nearest: (corner: CropCorner, distance: CGFloat)?
    for corner in CropCorner.allCases {
      let distance = hypot(
        point.x - position(of: corner, in: rect).x,
        point.y - position(of: corner, in: rect).y)
      if distance <= reach, distance < (nearest?.distance ?? .infinity) {
        nearest = (corner, distance)
      }
    }
    return nearest?.corner
  }

  /// Where `corner` is on `rect`.
  static func position(of corner: CropCorner, in rect: CGRect) -> CGPoint {
    switch corner {
    case .topLeading: CGPoint(x: rect.minX, y: rect.minY)
    case .topTrailing: CGPoint(x: rect.maxX, y: rect.minY)
    case .bottomLeading: CGPoint(x: rect.minX, y: rect.maxY)
    case .bottomTrailing: CGPoint(x: rect.maxX, y: rect.maxY)
    }
  }

  /// `rect` with `corner` moved to `point`, the opposite corner kept where it is: free, with no
  /// aspect held. The moved corner stays inside `bounds` and leaves at least `minSide` on each
  /// side.
  static func moved(
    _ rect: CGRect, corner: CropCorner, to point: CGPoint, within bounds: CGRect,
    minSide: CGFloat = minSide
  ) -> CGRect {
    var left = rect.minX
    var right = rect.maxX
    var top = rect.minY
    var bottom = rect.maxY
    switch corner {
    case .topLeading, .bottomLeading:
      left = min(max(point.x, bounds.minX), right - minSide)
    case .topTrailing, .bottomTrailing:
      right = max(min(point.x, bounds.maxX), left + minSide)
    }
    switch corner {
    case .topLeading, .topTrailing:
      top = min(max(point.y, bounds.minY), bottom - minSide)
    case .bottomLeading, .bottomTrailing:
      bottom = max(min(point.y, bounds.maxY), top + minSide)
    }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  /// `rect` turned a quarter turn clockwise with a photo of `photo` points before the turn: where
  /// the same part of the photo is afterwards.
  static func rotated(_ rect: CGRect, in photo: CGSize) -> CGRect {
    CGRect(x: photo.height - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
  }

  /// Whether `rect` is the whole of a photo of `photo` points, to a pixel.
  static func isWhole(_ rect: CGRect, of photo: CGSize) -> Bool {
    let whole = CGRect(origin: .zero, size: photo)
    return abs(rect.minX - whole.minX) < 1 && abs(rect.minY - whole.minY) < 1
      && abs(rect.width - whole.width) < 1 && abs(rect.height - whole.height) < 1
  }
}
