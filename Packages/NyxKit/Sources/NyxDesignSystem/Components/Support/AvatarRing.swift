import SwiftUI

/// The tile of an avatar, logo or placeholder: the glass ring of `GlassButton` and `BadgeCount`
/// around a `content` fill, `size` square in all. `content` is handed the side of the area inside
/// the ring and draws on that fill, so an icon or initials take `onContent` and a picture covers it.
///
/// `onList` sets the tile on the 0.92 background of a list row, under the ring, as the row's other
/// glass.
struct AvatarRing<Content: View>: View {
  /// The width of the ring, in points.
  static var inset: CGFloat { 3 }
  /// The alpha of the background under the ring of a list row's tile.
  static var listBackgroundAlpha: Float { 0.92 }

  @Environment(\.nyxTheme) private var theme

  let size: CGFloat
  let cornerRadius: CGFloat
  let onList: Bool
  let content: (CGFloat) -> Content

  init(
    size: CGFloat, cornerRadius: CGFloat, onList: Bool = false,
    @ViewBuilder content: @escaping (CGFloat) -> Content
  ) {
    self.size = size
    self.cornerRadius = cornerRadius
    self.onList = onList
    self.content = content
  }

  /// The side of the area inside the ring of a tile `size` square.
  static func innerSide(size: CGFloat) -> CGFloat {
    size - 2 * inset
  }

  var body: some View {
    let inner = Self.innerSide(size: size)
    let outerShape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
    let innerShape = RoundedRectangle(
      cornerRadius: max(cornerRadius - Self.inset, 0), style: .circular)
    content(inner)
      .foregroundStyle(theme.colors.onContent)
      .frame(width: inner, height: inner)
      .background(theme.colors.content, in: innerShape)
      .clipShape(innerShape)
      .padding(Self.inset)
      .glassRing(in: outerShape)
      .background {
        if onList {
          outerShape.fill(theme.colors.background.copy(alpha: Self.listBackgroundAlpha))
        }
      }
      .frame(width: size, height: size)
  }
}
