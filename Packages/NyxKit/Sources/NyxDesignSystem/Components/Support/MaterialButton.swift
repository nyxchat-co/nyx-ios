import SwiftUI

/// Material 3's `Button`, which `FlatButton.kt` builds on: `label` centred on a
/// `containerColor` fill in `shape`, inside `contentPadding`, at least 58 by 40 points
/// (`ButtonDefaults.MinWidth` and `MinHeight`), with the press layer in `contentColor`, the colour
/// a Material button gives its content and its ripple.
///
/// A `borderColor` draws a 1-point border inside `shape`: Material 3's `OutlinedButton`, whose
/// `BorderStroke` is 1 dp of `outline`. Screens that draw a plain Material button, such as the
/// security warning, use it as it is.
public struct MaterialButton<Label: View>: View {
  /// `ButtonDefaults.ContentPadding`: 24 dp leading and trailing, 8 dp top and bottom.
  public static var defaultContentPadding: EdgeInsets {
    EdgeInsets(top: .ui(8), leading: .ui(24), bottom: .ui(8), trailing: .ui(24))
  }

  /// `ButtonDefaults.TextButtonContentPadding`: 12 dp leading and trailing, 8 dp top and bottom.
  static var textButtonContentPadding: EdgeInsets {
    EdgeInsets(top: .ui(8), leading: .ui(12), bottom: .ui(8), trailing: .ui(12))
  }

  /// `ButtonDefaults.MinWidth`.
  static var minWidth: CGFloat { 58 }
  /// `ButtonDefaults.MinHeight`.
  static var minHeight: CGFloat { 40 }

  let containerColor: NyxColor
  let contentColor: NyxColor
  let shape: AnyShape
  let contentPadding: EdgeInsets
  let fillsWidth: Bool
  let height: CGFloat?
  let enabled: Bool
  let borderColor: NyxColor?
  let action: () -> Void
  @ViewBuilder let label: () -> Label

  /// `contentPadding` defaults to `ButtonDefaults.ContentPadding`; `fillsWidth` stretches the
  /// button across the width it is offered, and `height` fixes its height.
  public init(
    containerColor: NyxColor,
    contentColor: NyxColor,
    shape: AnyShape,
    contentPadding: EdgeInsets = Self.defaultContentPadding,
    fillsWidth: Bool = false,
    height: CGFloat? = nil,
    enabled: Bool = true,
    borderColor: NyxColor? = nil,
    action: @escaping () -> Void,
    @ViewBuilder label: @escaping () -> Label
  ) {
    self.containerColor = containerColor
    self.contentColor = contentColor
    self.shape = shape
    self.contentPadding = contentPadding
    self.fillsWidth = fillsWidth
    self.height = height
    self.enabled = enabled
    self.borderColor = borderColor
    self.action = action
    self.label = label
  }

  public var body: some View {
    Button(action: action) {
      label()
        .foregroundStyle(contentColor)
        .padding(contentPadding)
        .frame(minWidth: Self.minWidth, minHeight: Self.minHeight)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
        .frame(height: height)
        .background(containerColor, in: shape)
        .overlay {
          if let borderColor {
            shape.stroke(borderColor.color, lineWidth: 2).clipShape(shape)
          }
        }
    }
    .buttonStyle(NyxPressStyle(color: contentColor, shape: shape))
    .disabled(!enabled)
  }
}

/// Material 3's `TextButton`: `label` on a transparent capsule, with the press layer in the
/// scheme's `primary`, the content colour Material gives it. The label sets its own colour.
public struct TextButton<Label: View>: View {
  @Environment(\.nyxTheme) private var theme
  let fillsWidth: Bool
  let action: () -> Void
  @ViewBuilder let label: () -> Label

  public init(
    fillsWidth: Bool = false, action: @escaping () -> Void,
    @ViewBuilder label: @escaping () -> Label
  ) {
    self.fillsWidth = fillsWidth
    self.action = action
    self.label = label
  }

  public var body: some View {
    MaterialButton(
      containerColor: ComposeColors.transparent,
      contentColor: theme.colors.content,
      shape: AnyShape(Capsule()),
      contentPadding: MaterialButton<Label>.textButtonContentPadding,
      fillsWidth: fillsWidth,
      action: action,
      label: label
    )
  }
}
