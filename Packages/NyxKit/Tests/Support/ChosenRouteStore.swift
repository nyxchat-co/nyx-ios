import NyxDomain
import NyxNetwork

extension MediatorRouteStore {
  /// A store over `preferences` whose level was chosen, as on an account past onboarding. A fresh
  /// store has no choice and reads as Maximum.
  public static func chosen(
    _ level: PrivacyLevel = .standard,
    preferences: any AutoDownloadPreferences = InMemoryAutoDownloadPreferences()
  ) -> MediatorRouteStore {
    let store = MediatorRouteStore(preferences: preferences)
    _ = store.chooseInitialLevel(level)
    return store
  }
}
