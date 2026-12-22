import SwiftUI

/// The tile of the note to self, where another conversation shows a person's or a group's avatar
/// (`NoteToSelfAvatar.kt`): the placeholder tile of a direct chat with no avatar, holding a
/// bookmark. The title next to it names the conversation, so the icon carries no spoken label.
public struct NoteToSelfAvatar: View {
  let size: CGFloat
  let cornerRadius: CGFloat

  public init(size: CGFloat, cornerRadius: CGFloat) {
    self.size = size
    self.cornerRadius = cornerRadius
  }

  public var body: some View {
    AvatarRing(size: size, cornerRadius: cornerRadius) { _ in
      NyxIconView(icon: .bookmark)
    }
  }
}

/// The tile of a person with no picture yet: the theatre masks, nearly three quarters of the tile, in the
/// on-content colour, filled, inside the same glass ring as an avatar.
public struct SilhouetteAvatar: View {
  @Environment(\.nyxTheme) private var theme
  let size: CGFloat
  let cornerRadius: CGFloat

  public init(size: CGFloat, cornerRadius: CGFloat) {
    self.size = size
    self.cornerRadius = cornerRadius
  }

  public var body: some View {
    AvatarRing(size: size, cornerRadius: cornerRadius) { _ in
      NyxIconView(icon: .maskFilled, size: size * Self.glyphFraction)
        .foregroundStyle(theme.colors.onContent)
    }
  }

  /// The masks' side as a share of the tile's.
  static let glyphFraction: CGFloat = 0.72
}
