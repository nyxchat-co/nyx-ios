import SwiftUI

/// The two grays of a flat solid fill: a button, and a muted surface such as a disabled button or
/// an unselected chip. What the surface floats over never shows through.
public enum GrayTone {
  case button
  case muted

  public func color(in palette: NyxPalette) -> NyxColor {
    palette.content.copy(alpha: self == .button ? 0.25 : 0.12)
      .compositeOver(palette.background)
  }
}

private struct GlassStillKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// Whether glass below paints the theme background in place of the blur of what is behind it,
  /// for a surface that is itself blurred under a modal.
  var glassStill: Bool {
    get { self[GlassStillKey.self] }
    set { self[GlassStillKey.self] = newValue }
  }
}

private struct GlassBase<S: Shape>: View {
  let shape: S
  @Environment(\.nyxTheme) private var theme
  @Environment(\.glassStill) private var still

  var body: some View {
    if still {
      shape.fill(theme.colors.background)
    } else {
      shape.fill(.ultraThinMaterial)
    }
  }
}

private struct GlassRing<S: InsettableShape>: ViewModifier {
  let shape: S
  @Environment(\.nyxTheme) private var theme

  func body(content: Content) -> some View {
    content.background {
      ZStack {
        GlassBase(shape: shape)
        shape
          .fill(theme.colors.accentBrush)
          .overlay(
            shape.strokeBorder(theme.colors.glassRim, lineWidth: GlassStyle.borderWidth))
      }
    }
  }
}

private struct GlassFill<S: Shape, Through: View>: ViewModifier {
  let shape: S
  let rim: Bool
  let through: Through
  @Environment(\.nyxTheme) private var theme

  func body(content: Content) -> some View {
    content
      .background {
        GlassBase(shape: shape)
          .overlay(through)
          .overlay(shape.fill(theme.colors.content.copy(alpha: 0.05)))
          .overlay {
            if rim {
              // Twice the hairline, centred on the edge: the clip leaves the half inside it
              shape.stroke(theme.colors.glassRim, lineWidth: 2 * GlassStyle.borderWidth)
            }
          }
      }
      .clipShape(shape)
  }
}

/// What a full-screen cover shows behind its content: the blur of the screen under it, the scrim
/// and the strong sheet glass.
struct SheetBackdrop: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Rectangle().fill(.ultraThinMaterial)
      .overlay(theme.colors.scrim.color)
      .overlay(theme.colors.sheetGlassStrong.color)
  }
}

private struct ModalBlurModifier: ViewModifier {
  let active: Bool
  @Environment(\.displayScale) private var displayScale

  func body(content: Content) -> some View {
    content
      // A blur further out keeps the glass still, whatever this one does
      .transformEnvironment(\.glassStill) { $0 = $0 || active }
      .blur(radius: active ? ModalBlur.radius(displayScale: displayScale) : 0)
  }
}

extension View {
  /// The ring of a glass button, badge or mark behind this view: the blur of what is behind it,
  /// the accent gradient and the rim inside the shape's edge.
  public func glassRing<S: InsettableShape>(in shape: S) -> some View {
    modifier(GlassRing(shape: shape))
  }

  /// Full glass cut to `shape`: the blur of what is behind it under a faint fill of the content
  /// colour, with the rim when `rim` is set. `through` sits on the blur, under the fill: what a
  /// surface inside a list cell shows of the cell.
  public func glassFill<S: Shape>(in shape: S, rim: Bool = true) -> some View {
    glassFill(in: shape, rim: rim) { EmptyView() }
  }

  public func glassFill<S: Shape>(
    in shape: S, rim: Bool = true, @ViewBuilder through: () -> some View
  ) -> some View {
    modifier(GlassFill(shape: shape, rim: rim, through: through()))
  }

  /// A flat solid gray fill of `tone` in `shape`.
  public func grayFill<S: Shape>(in shape: S, tone: GrayTone) -> some View {
    modifier(GrayFill(shape: shape, tone: tone))
  }

  /// Blurs this view under a modal when `active`, and makes its glass paint the theme background:
  /// a material inside a blurred view renders wrong.
  public func modalBlur(_ active: Bool) -> some View {
    modifier(ModalBlurModifier(active: active))
  }
}

private struct GrayFill<S: Shape>: ViewModifier {
  let shape: S
  let tone: GrayTone
  @Environment(\.nyxTheme) private var theme

  func body(content: Content) -> some View {
    content.background(tone.color(in: theme.colors), in: shape)
  }
}
