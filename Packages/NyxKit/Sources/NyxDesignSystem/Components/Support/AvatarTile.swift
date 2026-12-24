import SwiftUI

/// The tile of an avatar, logo or placeholder: a `content` fill, `size` square, that `content`
/// draws on edge to edge. An icon or initials take `onContent`; a picture covers the fill. With
/// `hasPhoto` a hairline runs inside the edge, over the picture; initials and icons get none.
struct AvatarTile<Content: View>: View {
  /// The width of the hairline over a picture, in points.
  static var hairlineWidth: CGFloat { 0.5 }

  @Environment(\.nyxTheme) private var theme

  let size: CGFloat
  let cornerRadius: CGFloat
  let hasPhoto: Bool
  let content: () -> Content

  init(
    size: CGFloat, cornerRadius: CGFloat, hasPhoto: Bool = false,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.size = size
    self.cornerRadius = cornerRadius
    self.hasPhoto = hasPhoto
    self.content = content
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
    content()
      .foregroundStyle(theme.colors.onContent)
      .frame(width: size, height: size)
      .background(theme.colors.content, in: shape)
      .clipShape(shape)
      .overlay {
        if hasPhoto {
          shape.strokeBorder(theme.colors.photoHairline.color, lineWidth: Self.hairlineWidth)
        }
      }
  }
}
