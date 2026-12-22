import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureOnboarding
@testable import NyxL10n

/// The welcome page on the smallest phone the app runs on (iOS 17: the iPhone SE, 375 x 667 points
/// with a 20 point status bar), held upright: nyx-android's `WelcomeLayoutUiTest`. Everything up to
/// "Set up" fits the screen without a scroll, so the page needs no more height than the screen has.
@MainActor
struct WelcomeLayoutTests {
  @Test("should fit the page, with Set up, in an iPhone SE screen")
  func fitsASmallPhone() {
    let page = WelcomeContent(
      state: WelcomeUiState(currentLanguage: Language(code: "en", displayName: "English")),
      restoreState: WelcomeRestoreUiState(),
      onLanguageButtonClicked: {}, onSetupClicked: {}, onLanguageSelected: { _ in },
      onLanguageModalDismissed: {}, onRestoreOrTransferClicked: {}, onModeChosen: { _ in },
      onChoiceDismissed: {}
    )
    .nyxTheme()

    let needed = LayoutHost.fittingSize(
      of: page, proposal: CGSize(width: 375, height: CGFloat.infinity))

    #expect(needed.height <= 647, "the page needs \(needed.height) points")
  }
}

/// The welcome carousel's endless loop: nyx-android's `SecurityFeatureCarousel`, which scrolls
/// item by item, rests 2000 ms on each, and never reaches an end.
struct CarouselAutoScrollTests {
  @Test("should go back a turn once a whole turn has scrolled, where the same rows show")
  func wrap() {
    #expect(CarouselAutoScroll.wrapped(.ui(684)) == .ui(684))
    #expect(CarouselAutoScroll.wrapped(.ui(760)) == 0)
    // A carousel of five items draws the turn and the six rows below it.
    #expect(CarouselAutoScroll.rowCount(height: .ui(368)) == 16)
  }

  @Test(
    "should fit as many whole items as the room holds, three at least",
    arguments: [(0.0, 216.0), (291.0, 216.0), (292.0, 292.0), (500.0, 444.0), (2000.0, 748.0)])
  func fittedHeight(room: CGFloat, height: CGFloat) {
    #expect(abs(CarouselAutoScroll.fittedHeight(for: .ui(room)) - .ui(height)) < 1e-9)
  }
}

/// The change-PIN screen's messages.
@MainActor
struct PinSetupContentTests {
  @Test("should give every change-PIN error a message of its own")
  func changePinMessages() {
    let messages = ChangePinError.allCases.map(ChangePinStateView.message(for:))
    #expect(Set(messages).count == ChangePinError.allCases.count)
    #expect(ChangePinStateView.message(for: .lockedOut) == L10n.string(.changePinErrorLockedOut))
  }
}

/// The PIN setup screen's copy.
struct PinSetupLayoutTests {
  @Test("should say the plain title and confirm line, without please or your")
  func plainCopy() throws {
    let defaults = try #require(UserDefaults(suiteName: "PinSetupLayoutTests.\(UUID().uuidString)"))
    let english = Localizer(defaults: defaults, systemLanguages: { ["en-US"] })

    #expect(english.string(.pinSetupMainTitle) == "Set a PIN")
    #expect(english.string(.pinSetupConfirmInstruction) == "Confirm PIN")
  }
}
