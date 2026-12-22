import NyxDomain
import Observation

/// The choice of palette, for the setup step and for Settings.
/// A selection is stored and applied at once through the store, whose changes the app's root
/// follows; nothing here restarts anything.
@MainActor
@Observable
public final class AppearanceViewModel {
  /// The stored choice.
  public private(set) var mode: ThemeMode

  @ObservationIgnored private let store: ThemeModeStore

  public init(store: ThemeModeStore) {
    self.store = store
    mode = store.mode
  }

  /// Follows the stored choice until the caller's task is cancelled.
  public func observe() async {
    for await stored in store.observe() {
      mode = stored
    }
  }

  /// Stores and applies `mode`. A write the preferences refuse leaves the choice where it was, and
  /// the cards with it.
  public func select(_ mode: ThemeMode) {
    try? store.set(mode)
  }
}
