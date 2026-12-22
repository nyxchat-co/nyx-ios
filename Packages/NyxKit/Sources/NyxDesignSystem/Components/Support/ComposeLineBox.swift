import SwiftUI

extension View {
  /// Draws the text in `style`, as `nyxTextStyle(_:)` does, in Compose's line box: each line
  /// `style.lineHeight` tall, the extra split above the first line and below the last, so a text
  /// stands as tall as on Android whether it takes one line or several.
  ///
  /// A style whose line is tighter than its font's draws the font's own line, as
  /// `nyxTextStyle(_:)` does: the text then stands taller than on Android (`docs/parity.md`, Text
  /// metrics).
  public func nyxTextStyleInLineBox(_ style: NyxTextStyle) -> some View {
    modifier(ComposeLineBox(style: style))
  }
}

/// The half leading Compose puts above the first line of a text and below its last, which
/// SwiftUI's line spacing leaves out.
public struct ComposeLineBox: ViewModifier {
  let style: NyxTextStyle

  /// One point, scaled with Dynamic Type as `nyxTextStyle(_:)` scales.
  @NyxScale private var point: CGFloat

  public init(style: NyxTextStyle) {
    self.style = style
    _point = NyxScale(relativeTo: style.dynamicTypeStyle)
  }

  public func body(content: Content) -> some View {
    let fontLineHeight = NyxFont.uiFont(for: style, size: style.fontSize * point).lineHeight
    content
      .nyxTextStyle(style)
      .padding(
        .vertical,
        Self.halfLeading(lineHeight: style.lineHeight * point, fontLineHeight: fontLineHeight))
  }

  /// Half of what a `lineHeight` line adds to the font's own line, or nothing for a line tighter
  /// than the font's, which `nyxTextStyle(_:)` draws at the font's own height.
  public static func halfLeading(lineHeight: CGFloat, fontLineHeight: CGFloat) -> CGFloat {
    max(0, lineHeight - fontLineHeight) / 2
  }
}
