import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The round glass button that takes a chat back to its newest message in one tap, shown once the
/// user has scrolled away from it: nyx-android's `JumpToLatestButton`. `unseenCount` messages that
/// arrived meanwhile sit as a badge centred on the circle's top-trailing point, at
/// 45 degrees; none, no badge.
///
/// The button's box is the circle alone, so its centre is the circle's centre: the badge overhangs
/// it without taking layout room, and `transition` scales the button about that centre.
struct JumpToLatestButton: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.layoutDirection) private var layoutDirection
  /// The button's width and height, 44 dp.
  static let buttonSize: CGFloat = .ui(44)

  /// How far the badge's centre sits from the button's centre along each axis: the circle's
  /// radius at 45 degrees, to the right and up.
  static let badgeCentreOffset: CGFloat = buttonSize / 2 * CGFloat(2).squareRoot() / 2

  /// The arrow: a down arrow, which a chevron of 12 points in a 24 point box was too small to be.
  static let icon = NyxIcon.arrowNarrowDown

  /// The size of the arrow's box, where the glyph spans two thirds of it.
  static let iconSize: CGFloat = NyxDimensions.iconSizeMedium

  /// What the button scales from as it appears and scales to as it goes: nothing, about its own
  /// centre, so it grows out of the place it stays in and moves along no axis.
  static let hiddenScale: CGFloat = 0
  static let scaleAnchor = UnitPoint.center

  /// The button's way in and out: scaled between nothing and full size about its centre, fading
  /// with it. The ancestor that places it keeps its padding outside the transitioning view, so
  /// the centre it scales about stays the button's own.
  static var transition: AnyTransition {
    .scale(scale: hiddenScale, anchor: scaleAnchor).combined(with: .opacity)
  }

  let unseenCount: Int
  let onClick: () -> Void

  var body: some View {
    Button(action: onClick) {
      NyxIconView(icon: Self.icon, size: Self.iconSize, label: L10n.string(.chatJumpToLatest))
        .fontWeight(.semibold)
        .foregroundStyle(theme.colors.content.color)
        .frame(width: Self.buttonSize, height: Self.buttonSize)
        .glassFill(in: RoundedRectangle(cornerRadius: .ui(50), style: .circular))
        .contentShape(Circle())
    }
    .buttonStyle(NyxPressStyle())
    .overlay(alignment: .center) {
      if unseenCount > 0 {
        BadgeCount(count: unseenCount)
          .offset(
            x: layoutDirection == .rightToLeft ? -Self.badgeCentreOffset : Self.badgeCentreOffset,
            y: -Self.badgeCentreOffset)
      }
    }
  }
}
