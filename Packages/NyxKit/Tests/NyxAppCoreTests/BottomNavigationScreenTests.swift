import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import NyxAppCore

/// The tab bar read through its view tree, which `NavigationUITests` read on the simulator after
/// the onboarding: the four tabs by their names, the one that is current, and the tap that
/// switches tabs. The bar is drawn from the state `MainTabView` gives it; no test boots the app.
/// What the tab's own screen shows once it is switched to is the screen's own tests: the content
/// that follows the current tab is a `switch` over `MainTabView`'s own `@State`, read on the
/// running app. The selected trait VoiceOver reads is the one of the tab drawn as current, and the
/// tab the main screen opens on is the named `MainTabView.initialTab`.
@MainActor
@Suite
struct BottomNavigationScreenTests {
  private let taps = Recorder<BottomNavItem>()

  private func bar(
    current: BottomNavItem, badgeCount: Int = 0, isModalActive: Bool = false
  ) -> BottomNavigation {
    var bar = BottomNavigation(
      currentScreen: current, onNavigate: { taps.append($0) }, badgeCount: badgeCount)
    bar.isModalActive = isModalActive
    return bar
  }

  private func tab(_ item: BottomNavItem, in bar: BottomNavigation) throws
    -> InspectableView<ViewType.Button>
  {
    try bar.inspect().find(
      ViewType.Button.self,
      where: { try $0.accessibilityLabel().string() == L10n.string(item.titleKey) })
  }

  @Test("should offer the four tabs by name, each with its glyph")
  func fourTabsOneFilled() throws {
    let view = bar(current: .whistles)

    for item in BottomNavItem.allCases {
      let button = try tab(item, in: view)
      _ = try button.find(text: L10n.string(item.titleKey))
      _ = try button.find(ViewType.Shape.self)
    }
  }

  @Test("should read the current tab alone as selected, and every tab as a button")
  func selectedTraitIsOnTheCurrentTab() throws {
    for current in BottomNavItem.allCases {
      let view = bar(current: current)
      for item in BottomNavItem.allCases {
        let traits = try tab(item, in: view).accessibilityTraits()
        #expect(traits.contains(.isButton), "\(item) with \(current) current")
        #expect(
          traits.contains(.isSelected) == (item == current), "\(item) with \(current) current")
      }
    }
  }

  @Test("should open the main screen on Chats, selected in the bar it draws first")
  func opensOnChats() throws {
    #expect(MainTabView.initialTab == .chats)

    let view = bar(current: MainTabView.initialTab)

    #expect(try tab(.chats, in: view).accessibilityTraits().contains(.isSelected))
    for item in BottomNavItem.allCases where item != .chats {
      #expect(try !tab(item, in: view).accessibilityTraits().contains(.isSelected), "\(item)")
    }
  }

  @Test("should hand the tapped tab to the screen, whichever it is")
  func tapSwitchesTabs() throws {
    let view = bar(current: .chats)

    try tab(.whistles, in: view).tap()
    try tab(.settings, in: view).tap()
    try tab(.chats, in: view).tap()

    #expect(taps.values == [.whistles, .settings, .chats])
  }

  @Test("should count the unread messages on the Chats tab alone, and nothing at zero")
  func badgeIsOnChatsOnly() throws {
    let counted = bar(current: .settings, badgeCount: 3)
    let quiet = bar(current: .settings)

    #expect(try tab(.chats, in: counted).accessibilityValue().string() == "3")
    #expect(try tab(.whistles, in: counted).accessibilityValue().string().isEmpty)
    #expect(try tab(.chats, in: quiet).accessibilityValue().string().isEmpty)
  }

  @Test("should step aside, hidden and untouchable, while a modal shows over the tab")
  func stepsAsideForAModal() throws {
    let open = try bar(current: .chats).inspect().hStack()
    let covered = try bar(current: .chats, isModalActive: true).inspect().hStack()

    #expect(try !open.accessibilityHidden())
    #expect(open.allowsHitTesting())
    #expect(try covered.accessibilityHidden())
    #expect(!covered.allowsHitTesting())
  }
}
