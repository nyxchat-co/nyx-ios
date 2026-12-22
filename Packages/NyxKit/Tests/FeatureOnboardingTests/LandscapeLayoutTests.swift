import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureOnboarding

/// The onboarding screens on a phone turned sideways: nyx-android's `LandscapeLayoutUiTest`.
/// Nothing is cut off or out of reach: a screen taller than the window scrolls, and one that fits
/// does not. There is no separate landscape design.
@MainActor
struct LandscapeLayoutTests {
  /// An iPhone 15 upright.
  private static let portrait = CGSize(width: 390, height: 844)

  private var screens: [(name: String, view: AnyView)] {
    [
      (
        "Welcome",
        AnyView(
          WelcomeContent(
            state: WelcomeUiState(currentLanguage: Language(code: "en", displayName: "English")),
            restoreState: WelcomeRestoreUiState(),
            onLanguageButtonClicked: {}, onSetupClicked: {}, onLanguageSelected: { _ in },
            onLanguageModalDismissed: {}, onRestoreOrTransferClicked: {}, onModeChosen: { _ in },
            onChoiceDismissed: {}))
      ),
      (
        "Biometrics",
        AnyView(
          BiometricsContent(
            isEnrolled: true, errorMessage: nil, showSettingsModal: false, onAllowClicked: {},
            onMaybeLaterClicked: {}, onSettingsModalConfirmed: {},
            onSettingsModalDismissed: {}))
      ),
    ]
  }

  @Test(
    "should scroll an onboarding screen taller than its room, and not scroll one that fits",
    arguments: LayoutHost.sidewaysPhones)
  func onboardingScreensScroll(size: CGSize) {
    for screen in screens {
      let turned = LayoutHost.layOutScrollViews(screen.view.nyxTheme(), size: size)
      let upright = LayoutHost.layOutScrollViews(screen.view.nyxTheme(), size: Self.portrait)

      // A scroll view scrolls when its content is taller than what it shows, which is less than
      // the window while a bar is pinned under it
      #expect(
        turned.contains { $0.content.height > $0.viewport.height + 0.5 },
        "\(screen.name) at \(size)")
      #expect(
        upright.allSatisfy { $0.content.height <= $0.viewport.height + 0.5 }, "\(screen.name)")
    }
  }
}
