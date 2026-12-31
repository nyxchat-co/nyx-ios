import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxDesignSystem

/// `AppearanceViewModel`: the choice of palette the setup step and Settings share. The port of
/// nyx-android's `ThemeModeUseCasesTest`; the store itself is `ThemeModeTests`.
@MainActor
struct AppearanceViewModelTests {
  private let preferences = InMemoryAutoDownloadPreferences()
  private let store: ThemeModeStore

  init() {
    store = ThemeModeStore(preferences: preferences)
  }

  @Test("it starts on the stored choice, Dark before one is made")
  func startsOnTheStoredChoice() throws {
    #expect(AppearanceViewModel(store: store).mode == .dark)

    try store.set(.dark)

    #expect(AppearanceViewModel(store: store).mode == .dark)
  }

  @Test("a selection is stored and applied at once, and follows a change made elsewhere")
  func selectionIsStoredAndFollowed() async throws {
    let viewModel = AppearanceViewModel(store: store)
    let following = Task { await viewModel.observe() }
    defer { following.cancel() }

    viewModel.select(.light)

    #expect(store.mode == .light)
    #expect(preferences.values == [ThemeModeStore.key: "LIGHT"])
    // A restore sets the mode through the store, and the cards move with it
    try store.set(.dark)
    for _ in 0..<1_000 where viewModel.mode != .dark { await Task.yield() }
    #expect(viewModel.mode == .dark)
  }

  @Test("a write the preferences refuse leaves the choice where it was")
  func refusedWriteChangesNothing() {
    let refusing = ThemeModeStore(preferences: RefusingPreferences())
    let viewModel = AppearanceViewModel(store: refusing)

    viewModel.select(.light)

    #expect(refusing.mode == .dark)
    #expect(viewModel.mode == .dark)
  }
}

private struct RefusingPreferences: AutoDownloadPreferences {
  struct Refused: Error {}

  func getString(_ key: String) throws -> String? { nil }
  func putString(_ key: String, _ value: String) throws { throw Refused() }
  func putStrings(_ values: [String: String]) throws { throw Refused() }
}
