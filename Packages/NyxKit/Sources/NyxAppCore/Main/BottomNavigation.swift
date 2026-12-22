import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

extension BottomNavItem {
  /// The tab's label.
  var titleKey: L10nKey {
    switch self {
    case .chats: .navChats
    case .whistles: .navWhistles
    case .calls: .navCalls
    case .settings: .navSettings
    }
  }

  /// The tab's glyph, filled while the tab is selected and outlined otherwise.
  func icon(isSelected: Bool) -> NyxIcon {
    switch self {
    case .chats: isSelected ? .messageCircleFilled : .messageCircle
    case .whistles: isSelected ? .bellSchoolFilled : .bellSchool
    case .calls: isSelected ? .phoneFilled : .phone
    case .settings: isSelected ? .settingsFilled : .settings
    }
  }
}

/// The selection pill's progress for one tab: the horizontal `scale` of the pill, its `alpha`, and
/// the `reveal` of the filled glyph, which follows the pill's growth.
struct NavPillTarget: Equatable {
  var scale: Double
  var alpha: Double
  var reveal: Double

  static func target(isSelected: Bool) -> NavPillTarget {
    isSelected
      ? NavPillTarget(scale: 1, alpha: 1, reveal: 1) : NavPillTarget(scale: 0, alpha: 0, reveal: 0)
  }

  /// The radius of the circle that shows the filled glyph over the outlined one: it grows from the
  /// centre to half the glyph's diagonal, where the whole glyph shows.
  static func revealRadius(progress: Double, iconSide: Double) -> Double {
    max(progress, 0) * iconSide * 2.0.squareRoot() / 2
  }
}

/// The tab bar of the main screen: the four tabs, each its glyph over its
/// label, the selected one at full strength and the others at 0.6 of `onSurface`, and the unread
/// count on Chats. It draws over the tab's content, which shows blurred through it.
struct BottomNavigation: View {
  /// The current tab at full strength, and the others at 0.6, `SettingsDefaults.SUPPORTING_ALPHA`.
  static let selectedAlpha: Float = 1
  static let unselectedAlpha: Float = 0.6
  /// The bar's tint over the blur, white at 0.05.
  static let backgroundAlpha: Float = NavGlass.tintAlpha
  /// The label: 10 sp, medium, over `bodyLarge`.
  static let labelStyle = NyxTypography.ambient.merging(
    fontWeight: .medium, fontSize: .ui(10), lineHeight: .ui(12))
  /// The selection pill, as Material 3's navigation indicator: 56 x 32 pt, fully rounded, grown from
  /// its centre by a spring of damping 0.9 and stiffness 1400 while a spring of damping 1.0 and
  /// stiffness 1600 fades it in. SwiftUI takes a spring's response, 2 pi over the square root of
  /// the stiffness, for a unit mass.
  static let pillSize = CGSize(width: 56, height: 32)
  static let pillSizeAnimation = Animation.spring(
    response: 2 * Double.pi / 1400.0.squareRoot(), dampingFraction: 0.9)
  static let pillAlphaAnimation = Animation.spring(
    response: 2 * Double.pi / 1600.0.squareRoot(), dampingFraction: 1)
  /// `onSurface` at 0.12, so the pill reads in light and dark.
  static let pillColorAlpha: Float = 0.12
  /// The space between a tab's glyph and its label.
  static let labelSpacing: CGFloat = .ui(4)
  /// Where the badge sits from the glyph's top end: 12 dp right and 8 dp up.
  static let badgeOffset = CGSize(width: 12, height: -8)

  let currentScreen: BottomNavItem
  let onNavigate: (BottomNavItem) -> Void
  /// The unread messages across active, unmuted conversations; zero hides the badge.
  var badgeCount = 0
  /// Whether a modal shows over the screen, which blurs the tabs with the rest of it.
  var isModalActive = false
  /// Told the frame of the glass in the global space, for the layout tests.
  var onGlassFrame: ((CGRect) -> Void)?

  @Environment(\.nyxTheme) private var theme
  @Environment(\.layoutDirection) private var layoutDirection

  var body: some View {
    HStack(spacing: .ui(12)) {
      ForEach(BottomNavItem.allCases, id: \.self) { item in
        tab(item)
      }
    }
    .padding(.horizontal, .ui(20))
    .padding(.top, .ui(13))
    .padding(.bottom, .ui(7))
    .frame(maxWidth: .infinity, minHeight: NyxDimensions.bottomNavHeight)
    .background {
      NavGlass()
        // Measured inside the ignored safe area, where it is the glass's whole extent.
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
          onGlassFrame?(frame)
        }
        .ignoresSafeArea(edges: .bottom)
    }
    // A sheet of a tab reaches the screen's bottom edge, where this bar is drawn above it: while
    // a modal shows the bar steps aside, so the sheet's last row is seen and takes the tap, and no
    // tab is switched from behind the scrim. Android's modal is above its bar.
    .opacity(Self.opacity(isModalActive: isModalActive))
    .allowsHitTesting(!isModalActive)
    .accessibilityHidden(isModalActive)
    .animation(.easeInOut(duration: 0.2), value: isModalActive)
  }

  /// How much of the bar shows: all of it, and none while a modal is up.
  static func opacity(isModalActive: Bool) -> Double { isModalActive ? 0 : 1 }

  /// The outlined glyph, with the filled one uncovered over it by a circle growing from the centre.
  private func glyph(_ item: BottomNavItem, isSelected: Bool) -> some View {
    let side = NyxDimensions.iconSizeMedium
    let diameter = NavPillTarget.revealRadius(progress: 1, iconSide: side) * 2
    return ZStack {
      NyxIconView(icon: item.icon(isSelected: false))
      NyxIconView(icon: item.icon(isSelected: true))
        .mask {
          Circle()
            .frame(width: diameter, height: diameter)
            .scaleEffect(NavPillTarget.target(isSelected: isSelected).reveal)
            .animation(Self.pillSizeAnimation, value: isSelected)
        }
    }
  }

  private func tab(_ item: BottomNavItem) -> some View {
    let isSelected = item == currentScreen
    let color = theme.colorScheme.onSurface.copy(
      alpha: isSelected ? Self.selectedAlpha : Self.unselectedAlpha)
    return Button {
      onNavigate(item)
    } label: {
      VStack(spacing: Self.labelSpacing) {
        glyph(item, isSelected: isSelected)
          .foregroundStyle(color)
          .background {
            let pill = NavPillTarget.target(isSelected: isSelected)
            Capsule()
              .fill(theme.colorScheme.onSurface.copy(alpha: Self.pillColorAlpha).color)
              .frame(width: Self.pillSize.width, height: Self.pillSize.height)
              .scaleEffect(x: pill.scale, y: 1)
              .animation(Self.pillSizeAnimation, value: isSelected)
              .opacity(pill.alpha)
              .animation(Self.pillAlphaAnimation, value: isSelected)
          }
          .overlay(alignment: .topTrailing) {
            if item == .chats, badgeCount > 0 {
              BadgeCount(count: badgeCount)
                .fixedSize()
                .offset(
                  x: layoutDirection == .rightToLeft
                    ? -Self.badgeOffset.width : Self.badgeOffset.width,
                  y: Self.badgeOffset.height)
            }
          }

        Text(L10n.string(item.titleKey))
          .nyxTextStyle(Self.labelStyle)
          .foregroundStyle(color)
          .lineLimit(1)
      }
      .modalBlur(isModalActive)
      .frame(maxWidth: .infinity, minHeight: .ui(48))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // A tab, with its selection: Compose's `selectable` with `Role.Tab`. The label says the
    // tab's name; the glyph says nothing more.
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.string(item.titleKey))
    .accessibilityValue(item == .chats && badgeCount > 0 ? String(badgeCount) : "")
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
  }
}

#Preview("BottomNavigation") {
  VStack {
    Spacer()
    BottomNavigation(currentScreen: .chats, onNavigate: { _ in }, badgeCount: 3)
  }
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
