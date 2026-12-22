import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `MessageTextSize` and `MessageTextSizeStore`: nyx-android's `MessageTextSizeStoreTest`. The
/// multipliers, and how the size is kept.
@Suite
struct MessageTextSizeTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  @Test("the four steps scale by 0.88, 1, 1.15 and 1.3, Normal being the default")
  func steps() {
    #expect(MessageTextSize.allCases.map(\.scale) == [0.88, 1, 1.15, 1.3])
    #expect(MessageTextSize.default == .normal)
  }

  @Test("it reads Normal before any choice is made")
  func readsNormalByDefault() {
    #expect(MessageTextSizeStore(preferences: preferences).size == .normal)
  }

  @Test("a saved size is the value at once and after the preferences are opened again, by name")
  func savesByName() throws {
    let store = MessageTextSizeStore(preferences: preferences)

    try store.set(.extraLarge)

    #expect(store.size == .extraLarge)
    #expect(MessageTextSizeStore(preferences: preferences).size == .extraLarge)
    #expect(try preferences.getString(MessageTextSizeStore.key) == "EXTRA_LARGE")
  }

  @Test("a stored value that is not ours reads as Normal, and a reset puts Normal back")
  func unknownAndReset() throws {
    try preferences.putString(MessageTextSizeStore.key, "HUGE")
    let store = MessageTextSizeStore(preferences: preferences)
    #expect(store.size == .normal)

    try store.set(.large)
    store.reset()
    #expect(store.size == .normal)
  }
}
