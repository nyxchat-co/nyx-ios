import SwiftUI

/// The thin bar of a screen whose large title scrolls with its content: the back arrow, and beside
/// it the same title in small type once the large one has gone behind the bar. The caller sets the
/// bar's padding and background, so each screen keeps the arrow where it sits at rest.
public struct ScrollTitleBar<Arrow: View>: View {
  let title: String
  let showsTitle: Bool
  @ViewBuilder let arrow: () -> Arrow

  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(title: String, showsTitle: Bool, @ViewBuilder arrow: @escaping () -> Arrow) {
    self.title = title
    self.showsTitle = showsTitle
    self.arrow = arrow
  }

  public var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      arrow()
      Text(title)
        .nyxTextStyle(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(showsTitle ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showsTitle)
        // The large title carries the header trait; this one only repeats it once that is gone.
        .accessibilityHidden(!showsTitle)
    }
  }
}

/// When the small title replaces the large one.
public enum ScrollTitleRule {
  /// The large title has gone fully behind the bar once its bottom edge, measured from the top of
  /// the scrolling area, is at or above it.
  public static func isTitleGone(titleMaxY: CGFloat) -> Bool {
    titleMaxY <= 0
  }
}

extension View {
  /// Marks the large title inside a `ScrollView`: `isGone` flips when it has scrolled fully out of
  /// the top. Only the Bool is stored, so scrolling does not redraw the screen on every frame.
  public func scrollsIntoTitleBar(_ isGone: Binding<Bool>) -> some View {
    onGeometryChange(for: Bool.self) {
      ScrollTitleRule.isTitleGone(titleMaxY: $0.frame(in: .scrollView).maxY)
    } action: {
      isGone.wrappedValue = $0
    }
  }
}
