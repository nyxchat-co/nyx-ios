import CoreGraphics
import Foundation
import Observation

/// The three tools of the editor, in the order of its row.
enum EditorTool: CaseIterable {
  case crop
  case draw
  case blur
}

/// The pen's colours: content colours, not the theme's, so a drawing keeps its look on any theme.
enum PenColor: CaseIterable {
  case white
  case black
  case yellow
  case red
  case blue

  var color: CGColor {
    switch self {
    case .white: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    case .black: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    case .yellow: CGColor(srgbRed: 1, green: 0.839, blue: 0.039, alpha: 1)
    case .red: CGColor(srgbRed: 1, green: 0.271, blue: 0.227, alpha: 1)
    case .blue: CGColor(srgbRed: 0.039, green: 0.518, blue: 1, alpha: 1)
    }
  }
}

/// The three widths of the pen and of the blur brush.
enum BrushWidth: CaseIterable {
  case thin
  case medium
  case thick

  /// The width as a fraction of the photo's long edge, for the pen.
  var penFraction: CGFloat {
    switch self {
    case .thin: 0.004
    case .medium: 0.009
    case .thick: 0.018
    }
  }

  /// The width as a fraction of the photo's long edge, for the blur brush.
  var blurFraction: CGFloat {
    switch self {
    case .thin: 0.06
    case .medium: 0.10
    case .thick: 0.16
    }
  }
}

/// What the photo editor does, apart from its views (A13): the working bitmap, its undo, the crop
/// frame and the stroke under the finger.
///
/// The undo keeps the last few bitmaps in memory only, and goes with the model: nothing here is
/// written anywhere. Every edit but the crop frame is made into the bitmap at once, so a blur
/// replaces the pixels it covers and cannot be lifted off again, and an undo restores a bitmap
/// from before it was made.
@MainActor
@Observable
final class PhotoEditorModel {
  /// How many steps the undo goes back.
  static let historyLimit = 5

  private struct Step {
    let image: CGImage
    let cropRect: CGRect
  }

  private(set) var image: CGImage
  private(set) var tool: EditorTool = .crop
  /// The crop frame, in the photo's pixels from the top left. The photo is cut to it when the
  /// crop tool is left, or when the editor is done.
  private(set) var cropRect: CGRect
  var penColor: PenColor = .white
  var penWidth: BrushWidth = .medium
  var blurWidth: BrushWidth = .medium
  /// The stroke being made, drawn over `image` by the screen until the finger lifts, when it is
  /// made into the bitmap. A blur's `livePixelated` is the pixelated copy it shows through.
  private(set) var liveStroke: EditorStroke?
  private(set) var livePixelated: CGImage?
  /// Whether the finger is on a crop corner.
  private(set) var isDraggingCrop = false

  @ObservationIgnored private var history: [Step] = []
  @ObservationIgnored private var draggedCorner: CropCorner?

  init(image: CGImage) {
    self.image = image
    cropRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
  }

  var photoSize: CGSize { CGSize(width: image.width, height: image.height) }

  var canUndo: Bool { !history.isEmpty }

  /// Whether the photo differs from the one opened: a step in the undo, or a crop not yet made.
  var hasEdits: Bool { canUndo || !CropMath.isWhole(cropRect, of: photoSize) }

  // MARK: - Tools

  func select(_ next: EditorTool) {
    guard next != tool else { return }
    if tool == .crop { applyCrop() }
    tool = next
  }

  /// The width of the active brush in the photo's pixels.
  var brushWidthInPixels: CGFloat {
    let longEdge = CGFloat(max(image.width, image.height))
    return longEdge * (tool == .blur ? blurWidth.blurFraction : penWidth.penFraction)
  }

  // MARK: - Crop and rotate

  func rotate() {
    guard let turned = EditorBitmap.rotatedClockwise(image) else { return }
    let rect = CropMath.rotated(cropRect, in: photoSize)
    push()
    image = turned
    cropRect = rect
  }

  /// The crop frame back to the whole photo.
  func resetCrop() {
    cropRect = CGRect(origin: .zero, size: photoSize)
  }

  /// A finger went down at `point`, in the photo's pixels; `reach` is how near a corner it must
  /// be, in the same pixels.
  func beginCropDrag(at point: CGPoint, reach: CGFloat) {
    draggedCorner = CropMath.corner(at: point, of: cropRect, reach: reach)
    isDraggingCrop = draggedCorner != nil
  }

  func dragCrop(to point: CGPoint) {
    guard let corner = draggedCorner else { return }
    cropRect = CropMath.moved(
      cropRect, corner: corner, to: point, within: CGRect(origin: .zero, size: photoSize))
  }

  func endCropDrag() {
    draggedCorner = nil
    isDraggingCrop = false
  }

  /// Cuts the bitmap to the crop frame, as one step of the undo, when the frame is not the whole.
  private func applyCrop() {
    guard !CropMath.isWhole(cropRect, of: photoSize),
      let cut = EditorBitmap.cropped(image, to: cropRect)
    else { return }
    push()
    image = cut
    resetCrop()
  }

  // MARK: - Strokes

  func beginStroke(at point: CGPoint) {
    guard tool != .crop, liveStroke == nil else { return }
    let width = brushWidthInPixels
    liveStroke = EditorStroke(points: [point], width: width)
    if tool == .blur {
      let block = EditorBitmap.blurBlock(
        width: image.width, height: image.height, brushRadius: width / 2)
      livePixelated = EditorBitmap.pixelated(image, block: block)
    }
  }

  func extendStroke(to point: CGPoint) {
    liveStroke?.points.append(point)
  }

  /// The finger lifted: the stroke is made into the bitmap for good, as one step of the undo.
  func endStroke() {
    defer { cancelStroke() }
    guard let stroke = liveStroke else { return }
    let made: CGImage?
    switch tool {
    case .draw: made = EditorBitmap.drawn(image, stroke: stroke, color: penColor.color)
    case .blur:
      made = livePixelated.flatMap { EditorBitmap.blurred(image, pixelated: $0, stroke: stroke) }
    case .crop: made = nil
    }
    guard let made else { return }
    push()
    image = made
  }

  private func cancelStroke() {
    liveStroke = nil
    livePixelated = nil
  }

  // MARK: - Undo and the result

  func undo() {
    guard let last = history.popLast() else { return }
    cancelStroke()
    image = last.image
    cropRect = last.cropRect
  }

  /// The photo as edited, with the crop made; nil when it cannot be drawn. The model is not used
  /// after this.
  func finish() -> CGImage? {
    applyCrop()
    return image
  }

  /// Lets go of every bitmap, as the app's lock does: the edits are discarded.
  func discard() {
    cancelStroke()
    history.removeAll()
  }

  private func push() {
    history.append(Step(image: image, cropRect: cropRect))
    if history.count > Self.historyLimit { history.removeFirst() }
  }
}
