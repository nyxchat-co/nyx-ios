import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureSettings

@MainActor
struct SettingsTabHeaderTests {
  @Test("the Settings title is large at the top and small once the sections are scrolled")
  func shrinksOnScroll() {
    let settings = TabScreenHost(
      SettingsStateView(
        state: SettingsUiState(isLoading: false, displayName: SettingsFixture.name),
        reminder: BackupReminderUiState(), bottomContentPadding: 80, actions: SettingsActions()))
    let large = settings.titleInkHeight
    settings.scroll(to: 300)
    let small = settings.titleInkHeight
    settings.scroll(to: 0)

    #expect(small < large - 6)
    #expect(settings.titleInkHeight == large)
  }
}
