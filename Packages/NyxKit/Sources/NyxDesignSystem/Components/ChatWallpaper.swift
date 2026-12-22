import SwiftUI

/// The night-doodle wallpaper behind the messages of a chat: one tile repeated over the whole
/// screen, fixed to it so it does not move with the list. It is the theme's content colour at
/// `alpha`, over the background the screen draws first.
public struct ChatWallpaper: View {
  /// How strongly the lines show: the alpha of the content colour, per palette.
  public static let alphaDark = 0.07
  public static let alphaLight = 0.08

  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    // The asset is the 3x image alone, so one tile is 400 pt
    Image("ChatWallpaper", bundle: .module)
      .resizable(resizingMode: .tile)
      .foregroundStyle(
        theme.colors.content.color.opacity(
          theme.colors.isDark ? Self.alphaDark : Self.alphaLight)
      )
      .ignoresSafeArea()
      .accessibilityHidden(true)
      .allowsHitTesting(false)
  }
}
