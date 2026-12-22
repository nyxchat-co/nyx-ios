import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureOnboarding

/// The setup step after the PIN and the cards it offers. The port of nyx-android's
/// `AppearanceSetupScreenTest` and `ThemeChoiceCardsUiTest`.
@MainActor
struct AppearanceSetupScreenTests {
  private let store = ThemeModeStore(preferences: InMemoryAutoDownloadPreferences())
  private let continued = Recorder<Void>()

  private func screen() -> AppearanceSetupScreen {
    AppearanceSetupScreen(
      viewModel: AppearanceViewModel(store: store), onContinue: { continued.append(()) })
  }

  @Test("Dark is chosen, and Continue alone keeps it and goes on")
  func continueKeepsDark() throws {
    let tree = try screen().inspect()

    _ = try tree.find(text: L10n.string(.appearanceSetupTitle))
    try tree.find(button: L10n.string(.appearanceSetupContinue)).tap()

    #expect(store.mode == .dark)
    #expect(continued.values.count == 1)
  }

  @Test("a card applies its mode at once, before Continue", arguments: ThemeMode.allCases)
  func cardAppliesAtOnce(mode: ThemeMode) throws {
    try screen().inspect().find(
      ViewType.Button.self,
      where: { try $0.accessibilityIdentifier() == NyxTestTags.themeCard(mode) }
    ).tap()

    #expect(store.mode == mode)
    #expect(continued.values.isEmpty)
  }
}
