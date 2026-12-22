import SwiftUI

/// The press feedback of a Compose `clickable` or Material button, as a button style: while
/// pressed, a layer of `color` at the ripple's pressed opacity over the label, inside `shape`. It
/// fades in and out with the ripple's timings. iOS draws this state layer where Android draws its
/// expanding ripple.
///
/// The whole frame of the label takes touches, as a Compose `clickable` takes them over its layout
/// bounds whatever its clip.
///
/// `color` nil takes `nyxContentColor`, the ripple colour of a plain `clickable`; a Material button
/// passes its content colour.
public struct NyxPressStyle: ButtonStyle {
  var color: NyxColor?
  var shape: AnyShape = AnyShape(Rectangle())

  public init(color: NyxColor? = nil, shape: AnyShape = AnyShape(Rectangle())) {
    self.color = color
    self.shape = shape
  }

  public func makeBody(configuration: Configuration) -> some View {
    PressedLabel(configuration: configuration, color: color, shape: shape)
  }

  private struct PressedLabel: View {
    let configuration: Configuration
    let color: NyxColor?
    let shape: AnyShape
    @Environment(\.nyxContentColor) private var contentColor

    var body: some View {
      configuration.label
        .overlay {
          PressLayer(
            isPressed: configuration.isPressed,
            color: color ?? contentColor,
            shape: shape
          )
        }
        .contentShape(Rectangle())
    }
  }
}

/// A button style that draws the label as it is, with no press feedback: for a control drawn in
/// its disabled state, which takes no presses.
struct UnstyledButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
  }
}

/// The state layer of a pressed control: `color` at the ripple's pressed opacity inside `shape`,
/// faded in and out with the ripple's timings.
public struct PressLayer: View {
  let isPressed: Bool
  let color: NyxColor
  let shape: AnyShape

  public init(isPressed: Bool, color: NyxColor, shape: AnyShape) {
    self.isPressed = isPressed
    self.color = color
    self.shape = shape
  }

  public var body: some View {
    shape
      .fill(color.copy(alpha: ComposeMotion.pressedAlpha))
      .opacity(isPressed ? 1 : 0)
      .animation(isPressed ? ComposeMotion.pressIn : ComposeMotion.pressOut, value: isPressed)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// A Material `IconButton` of `size` points: `label` centred in it, a circular press layer of that
/// size, and touches taken over at least `NyxDimensions.minTouchTarget` square, as Material's
/// `minimumInteractiveComponentSize()` takes them around an icon button smaller than 48 dp,
/// without changing the layout.
public struct NyxIconButton<Label: View>: View {
  let size: CGFloat
  var enabled = true
  let action: () -> Void
  @ViewBuilder let label: () -> Label

  /// Material 3's `IconButton` is 40 dp, `IconButtonTokens.StateLayerSize`.
  public init(
    size: CGFloat = .ui(40),
    enabled: Bool = true,
    action: @escaping () -> Void,
    @ViewBuilder label: @escaping () -> Label
  ) {
    self.size = size
    self.enabled = enabled
    self.action = action
    self.label = label
  }

  public var body: some View {
    let inset = max(0, (NyxDimensions.minTouchTarget - size) / 2)
    Button(action: action) {
      label()
        .frame(width: size, height: size)
        .padding(inset)
    }
    .buttonStyle(NyxPressStyle(shape: AnyShape(Circle().inset(by: inset))))
    .padding(-inset)
    .disabled(!enabled)
  }
}

/// The place of a `NyxIconButton` of `size` points with no button in it: the same square in
/// the layout, which takes no touch. A header that hides its button for a while keeps its height
/// with it, so nothing jumps when the button comes back.
public struct NyxIconButtonSpace: View {
  let size: CGFloat

  public init(size: CGFloat = .ui(40)) {
    self.size = size
  }

  public var body: some View {
    Color.clear
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}
