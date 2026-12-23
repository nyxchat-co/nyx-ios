import CoreGraphics
import NyxL10n
import SwiftUI

/// The editor a pending photo opens before it is sent: crop and rotate, a pen, and a blur
/// brush, full screen over the night backdrop.
///
/// - **Top bar:** close, which asks first when there are edits, undo, which is there only while
///   there is something to undo, and Done.
/// - **Bottom:** the options of the active tool, then the three tools. In landscape the options
///   and the tools stand in two columns on the trailing edge.
/// - **Done** hands the edited bitmap to `onDone`; `onClose` is the way out without it.
/// - **The app lock** closes the editor and drops the edits, so nothing of the photo stays on
///   screen or in memory under the lock screen.
///
/// Drawing and blurring have no alternative for a screen reader; crop, rotate and Done work.
public struct PhotoEditorScreen: View {
  @Environment(\.nyxTheme) private var theme
  @State private var model: PhotoEditorModel
  @State private var confirmsDiscard = false

  let isAppLocked: Bool
  /// Done is writing the photo: its button waits and the editor cannot be left but by the lock.
  let isSaving: Bool
  let onDone: (CGImage) -> Void
  let onClose: () -> Void

  public init(
    image: CGImage, isAppLocked: Bool, isSaving: Bool = false, onDone: @escaping (CGImage) -> Void,
    onClose: @escaping () -> Void
  ) {
    _model = State(initialValue: PhotoEditorModel(image: image))
    self.isAppLocked = isAppLocked
    self.isSaving = isSaving
    self.onDone = onDone
    self.onClose = onClose
  }

  public var body: some View {
    GeometryReader { proxy in
      let landscape = proxy.size.width > proxy.size.height
      ZStack {
        theme.colorScheme.background.color.ignoresSafeArea()
        VStack(spacing: 0) {
          topBar
          if landscape {
            HStack(spacing: 0) {
              EditorCanvas(model: model)
              EditorTools(model: model, vertical: true)
                .padding(.horizontal, NyxDimensions.spacingMedium)
            }
          } else {
            EditorCanvas(model: model)
            EditorTools(model: model, vertical: false)
              .padding(.vertical, NyxDimensions.spacingMedium)
          }
        }
        .modalBlur(confirmsDiscard)

        if confirmsDiscard {
          WhistleConfirmationDialog(
            cancelText: L10n.string(.editorDiscardKeep),
            confirmText: L10n.string(.editorDiscardConfirm),
            onConfirm: close,
            onDismiss: { confirmsDiscard = false }
          ) {
            WhistleConfirmationMessage(
              title: L10n.string(.editorDiscardTitle), titleIsHeading: true,
              message: L10n.string(.editorDiscardBody))
          }
        }
      }
    }
    .onChange(of: isAppLocked, initial: true) { _, locked in
      if locked { close() }
    }
    .accessibilityAction(.escape, requestClose)
  }

  private var topBar: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      GlassButton(
        "", size: .small, enabled: !isSaving, icon: .x, isRound: true,
        contentDescription: L10n.string(.editorDiscardConfirm),
        fill: .transparent, onFill: theme.colors.content, action: requestClose)
      if model.canUndo {
        GlassButton(
          "", size: .small, icon: .arrowBackUp, isRound: true,
          contentDescription: L10n.string(.editorUndo),
          fill: .transparent, onFill: theme.colors.content, action: model.undo)
      }
      Spacer()
      GlassButton(
        L10n.string(.editorDone), size: .small, enabled: !isSaving, icon: .check,
        fitsOneLine: true, action: done)
    }
    .padding(.horizontal, NyxDimensions.spacingMedium)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }

  private func requestClose() {
    guard !isSaving else { return }
    if model.hasEdits { confirmsDiscard = true } else { close() }
  }

  private func close() {
    model.discard()
    onClose()
  }

  private func done() {
    guard !isSaving else { return }
    // Nothing was changed: the photo stays as it is, with no write of it
    guard model.hasEdits else {
      close()
      return
    }
    guard let edited = model.finish() else { return }
    onDone(edited)
  }
}

// MARK: - The photo

/// The photo, fitted between the bars, with the finger's strokes and the crop frame over it.
private struct EditorCanvas: View {
  let model: PhotoEditorModel

  @State private var touching = false
  /// True while a finger is down, and false again when the system cancels the touch too.
  @GestureState private var fingerDown = false

  /// How near a crop corner a finger must land to take it, in points.
  private static let cornerReach: CGFloat = .ui(36)

  var body: some View {
    GeometryReader { proxy in
      let photo = model.photoSize
      let fit = CropMath.fit(photo, in: proxy.size)
      ZStack {
        Image(decorative: model.image, scale: 1)
          .resizable()
          .interpolation(.medium)
          .frame(width: fit.width, height: fit.height)
          .position(x: fit.midX, y: fit.midY)
          .allowsHitTesting(false)
        if let stroke = model.liveStroke {
          LiveStroke(
            stroke: stroke, pixelated: model.livePixelated, color: model.penColor.color, fit: fit,
            photo: photo)
        }
        if model.tool == .crop {
          CropFrame(
            rect: CropMath.viewRect(model.cropRect, fit: fit, photo: photo),
            fit: fit, showsGrid: model.isDraggingCrop)
        }
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
          .updating($fingerDown) { _, state, _ in state = true }
          .onChanged { value in
            let point = CropMath.photoPoint(value.location, fit: fit, photo: photo)
            if !touching {
              touching = true
              begin(at: point, fit: fit)
            } else {
              extend(to: point)
            }
          }
      )
      .onChange(of: fingerDown) { _, down in
        guard !down else { return }
        touching = false
        model.endCropDrag()
        model.endStroke()
      }
    }
    .padding(.horizontal, NyxDimensions.spacingMedium)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }

  private func begin(at point: CGPoint, fit: CGRect) {
    if model.tool == .crop {
      let reach = Self.cornerReach / max(fit.width, 1) * model.photoSize.width
      model.beginCropDrag(at: point, reach: reach)
    } else {
      model.beginStroke(at: point)
    }
  }

  private func extend(to point: CGPoint) {
    if model.tool == .crop { model.dragCrop(to: point) } else { model.extendStroke(to: point) }
  }
}

/// The stroke under the finger, drawn over the photo as the finger moves: the pen's colour, or a
/// pixelated copy of the photo shown through the stroke. It is made into the bitmap when the finger
/// lifts, so no bitmap is copied for a touch.
private struct LiveStroke: View {
  let stroke: EditorStroke
  let pixelated: CGImage?
  let color: CGColor
  let fit: CGRect
  let photo: CGSize

  var body: some View {
    Canvas { context, _ in
      let scale = fit.width / max(photo.width, 1)
      var path = Path()
      for (index, point) in stroke.points.enumerated() {
        let shown = CGPoint(x: fit.minX + point.x * scale, y: fit.minY + point.y * scale)
        if index == 0 { path.move(to: shown) } else { path.addLine(to: shown) }
      }
      if stroke.points.count == 1, let first = path.currentPoint { path.addLine(to: first) }
      let style = StrokeStyle(lineWidth: stroke.width * scale, lineCap: .round, lineJoin: .round)
      if let pixelated {
        context.clip(to: path.strokedPath(style))
        context.draw(Image(decorative: pixelated, scale: 1), in: fit)
      } else {
        context.stroke(path, with: .color(Color(cgColor: color)), style: style)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The crop frame: the photo dimmed outside it, its edge, a thirds grid while a corner is dragged,
/// and a handle on each corner.
private struct CropFrame: View {
  let rect: CGRect
  let fit: CGRect
  let showsGrid: Bool

  private static let handleLength: CGFloat = .ui(22)
  private static let handleWidth: CGFloat = .ui(4)

  var body: some View {
    Canvas { context, _ in
      var dim = Path(fit)
      dim.addRect(rect)
      context.fill(dim, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
      context.stroke(Path(rect), with: .color(.white.opacity(0.9)), lineWidth: 1)
      if showsGrid {
        var grid = Path()
        for step in 1...2 {
          let x = rect.minX + rect.width * CGFloat(step) / 3
          let y = rect.minY + rect.height * CGFloat(step) / 3
          grid.move(to: CGPoint(x: x, y: rect.minY))
          grid.addLine(to: CGPoint(x: x, y: rect.maxY))
          grid.move(to: CGPoint(x: rect.minX, y: y))
          grid.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        context.stroke(grid, with: .color(.white.opacity(0.5)), lineWidth: 0.5)
      }
      for corner in CropCorner.allCases {
        context.stroke(
          handle(corner), with: .color(.white),
          style: StrokeStyle(lineWidth: Self.handleWidth, lineCap: .round, lineJoin: .round))
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// The L at `corner`, its arms running along the frame's edges.
  private func handle(_ corner: CropCorner) -> Path {
    let length = Self.handleLength
    let point = CropMath.position(of: corner, in: rect)
    let horizontal: CGFloat = (corner == .topLeading || corner == .bottomLeading) ? length : -length
    let vertical: CGFloat = (corner == .topLeading || corner == .topTrailing) ? length : -length
    var path = Path()
    path.move(to: CGPoint(x: point.x + horizontal, y: point.y))
    path.addLine(to: point)
    path.addLine(to: CGPoint(x: point.x, y: point.y + vertical))
    return path
  }
}

// MARK: - The tools

/// The options of the active tool above the row of tools, which are spread evenly; in landscape
/// the options stand in a column beside a column of the tools.
private struct EditorTools: View {
  let model: PhotoEditorModel
  let vertical: Bool

  var body: some View {
    if vertical {
      HStack(spacing: NyxDimensions.spacingSmall) {
        EditorOptions(model: model, vertical: true)
        VStack(spacing: NyxDimensions.spacingLarge) { tools }
      }
      .frame(maxHeight: .infinity)
    } else {
      VStack(spacing: NyxDimensions.spacingSmall) {
        EditorOptions(model: model, vertical: false)
        HStack(spacing: 0) {
          ForEach(EditorTool.allCases, id: \.self) { tool in
            ToolButton(tool: tool, isSelected: model.tool == tool) { model.select(tool) }
              .frame(maxWidth: .infinity)
          }
        }
      }
    }
  }

  @ViewBuilder private var tools: some View {
    ForEach(EditorTool.allCases, id: \.self) { tool in
      ToolButton(tool: tool, isSelected: model.tool == tool) { model.select(tool) }
    }
  }
}

/// A tool of the row: its glyph in a minimum touch target, over a circle of white at 20% while it is the
/// active one, as the call controls show what is on.
private struct ToolButton: View {
  @Environment(\.nyxTheme) private var theme
  let tool: EditorTool
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      NyxIconView(icon: icon, size: .ui(24))
        .foregroundStyle(theme.colors.content)
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .background {
          if isSelected { Circle().fill(theme.colors.content.copy(alpha: 0.2).color) }
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private var icon: NyxIcon {
    switch tool {
    case .crop: .crop
    case .draw: .brush
    case .blur: .droplet
    }
  }

  private var label: String {
    switch tool {
    case .crop: L10n.string(.editorCrop)
    case .draw: L10n.string(.editorDraw)
    case .blur: L10n.string(.editorBlur)
    }
  }
}

/// What the active tool offers above the row of tools: rotate and reset for the crop, widths and
/// colours for the pen, widths and a hint for the blur.
private struct EditorOptions: View {
  @Environment(\.nyxTheme) private var theme
  let model: PhotoEditorModel
  let vertical: Bool

  var body: some View {
    switch model.tool {
    case .crop:
      stack {
        OptionButton(
          icon: .rotateClockwise, label: L10n.string(.editorRotate), action: model.rotate)
        OptionButton(icon: .refresh, label: L10n.string(.editorReset), action: model.resetCrop)
      }
    case .draw:
      // Widths and colours on two lines in a row of options, in two columns in a column of them
      stack(vertical: !vertical) {
        stack { widths(selection: Bindable(model).penWidth) }
        stack { colours }
      }
    case .blur:
      VStack(spacing: NyxDimensions.spacingSmall) {
        stack { widths(selection: Bindable(model).blurWidth) }
        Text(L10n.string(.editorBlurHint))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.content.copy(alpha: 0.7))
          .multilineTextAlignment(.center)
          .padding(.horizontal, NyxDimensions.spacingMedium)
          .frame(maxWidth: vertical ? Self.hintColumnWidth : Self.hintRowWidth)
      }
    }
  }

  /// The widest the blur hint runs, as Android's `HINT_COLUMN_WIDTH` and `HINT_ROW_WIDTH`.
  private static let hintColumnWidth: CGFloat = .ui(140)
  private static let hintRowWidth: CGFloat = .ui(320)

  @ViewBuilder
  private func stack<Content: View>(
    vertical: Bool? = nil, @ViewBuilder _ content: () -> Content
  ) -> some View {
    if vertical ?? self.vertical {
      VStack(spacing: NyxDimensions.spacingSmall) { content() }
    } else {
      HStack(spacing: NyxDimensions.spacingSmall) { content() }
    }
  }

  @ViewBuilder
  private func widths(selection: Binding<BrushWidth>) -> some View {
    ForEach(BrushWidth.allCases, id: \.self) { width in
      WidthDot(width: width, isSelected: selection.wrappedValue == width) {
        selection.wrappedValue = width
      }
    }
  }

  @ViewBuilder private var colours: some View {
    ForEach(PenColor.allCases, id: \.self) { colour in
      Swatch(colour: colour, isSelected: model.penColor == colour) { model.penColor = colour }
    }
  }
}

private struct OptionButton: View {
  @Environment(\.nyxTheme) private var theme
  let icon: NyxIcon
  let label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      NyxIconView(icon: icon, size: .ui(24))
        .foregroundStyle(theme.colors.content)
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}

private struct WidthDot: View {
  @Environment(\.nyxTheme) private var theme
  let width: BrushWidth
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Circle()
        .fill(theme.colors.content.color)
        .frame(width: diameter, height: diameter)
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .background {
          if isSelected { Circle().fill(theme.colors.content.copy(alpha: 0.2).color) }
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private var diameter: CGFloat {
    switch width {
    case .thin: 6
    case .medium: 12
    case .thick: 20
    }
  }

  private var label: String {
    switch width {
    case .thin: L10n.string(.editorWidthThin)
    case .medium: L10n.string(.editorWidthMedium)
    case .thick: L10n.string(.editorWidthThick)
    }
  }
}

private struct Swatch: View {
  @Environment(\.nyxTheme) private var theme
  let colour: PenColor
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Circle()
        .fill(Color(cgColor: colour.color))
        .overlay { Circle().stroke(theme.colors.content.copy(alpha: 0.35).color, lineWidth: 1) }
        .frame(width: .ui(26), height: .ui(26))
        .padding(.ui(4))
        .overlay {
          if isSelected { Circle().stroke(theme.colors.content.color, lineWidth: 2) }
        }
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private var label: String {
    switch colour {
    case .white: L10n.string(.editorColorWhite)
    case .black: L10n.string(.editorColorBlack)
    case .yellow: L10n.string(.editorColorYellow)
    case .red: L10n.string(.editorColorRed)
    case .blue: L10n.string(.editorColorBlue)
    }
  }
}
