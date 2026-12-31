import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `ThemeMode` and `ThemeModeStore`: the port of nyx-android's `ThemeModeTest` and
/// `ThemeModeStoreTest`, with the stored text a name of the Kotlin enum.
@Suite(.timeLimit(.minutes(1)))
struct ThemeModeTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  @Test("dark is the default")
  func darkIsTheDefault() {
    #expect(ThemeMode.default == .dark)
  }

  @Test(
    "unset resolves to dark and a choice wins",
    arguments: [
      (nil as String?, false, true), (nil, true, true),
      ("PURPLE", false, true), ("DARK", false, true),
      ("LIGHT", true, false), ("LIGHT", false, false),
      ("SYSTEM", true, true), ("SYSTEM", false, false),
    ])
  func unsetResolvesToDark(stored: String?, systemDark: Bool, expected: Bool) {
    let mode = stored.flatMap { ThemeMode(name: $0) } ?? .default
    #expect(mode.isDark(systemDark: systemDark) == expected)
  }

  @Test(
    "dark and light ignore the phone, system follows it",
    arguments: [
      (ThemeMode.dark, false, true), (.dark, true, true),
      (.light, false, false), (.light, true, false),
      (.system, true, true), (.system, false, false),
    ])
  func whichModesAreDark(mode: ThemeMode, systemDark: Bool, expected: Bool) {
    #expect(mode.isDark(systemDark: systemDark) == expected)
  }

  @Test("a name is taken only when it is one of ours, letter for letter")
  func aNameIsTakenOnlyWhenItIsOurs() {
    for mode in ThemeMode.allCases {
      #expect(ThemeMode(name: mode.rawValue) == mode)
    }
    for name in ["", "dark", "Light", "PURPLE", "DARK ", "SYSTEM\n"] {
      #expect(ThemeMode(name: name) == nil, "name: \(name.debugDescription)")
    }
  }

  @Test("the store reads Dark before a choice, and for a stored value that is not a mode")
  func readsSystemWithoutAChoice() {
    #expect(ThemeModeStore(preferences: preferences).mode == .dark)

    preferences.values = [ThemeModeStore.key: "PURPLE"]

    #expect(ThemeModeStore(preferences: preferences).mode == .dark)
  }

  @Test("the store reads Dark when the preferences cannot be read")
  func readsSystemWhenTheStoreIsUnreadable() {
    #expect(ThemeModeStore(preferences: UnreadablePreferences()).mode == .dark)
  }

  @Test("a read that failed is tried again, and the stored choice is taken once it works")
  func aFailedReadIsRetried() {
    let store = ThemeModeStore(preferences: FailsOnce(stored: "LIGHT"))

    #expect(store.mode == .light)
  }

  @Test("an observer after a failed read sees the stored choice")
  func anObserverSeesTheChoiceAfterAFailedRead() async {
    let store = ThemeModeStore(preferences: FailsOnce(stored: "LIGHT"))
    var modes = store.observe().makeAsyncIterator()

    #expect(await modes.next() == .light)
  }

  @Test("a saved choice is the value at once, under theme_mode, and after the store is made again")
  func aSavedChoiceIsKept() throws {
    let store = ThemeModeStore(preferences: preferences)

    try store.set(.light)

    #expect(store.mode == .light)
    #expect(preferences.values == ["theme_mode": "LIGHT"])
    #expect(ThemeModeStore(preferences: preferences).mode == .light)
    try store.set(.dark)
    #expect(ThemeModeStore(preferences: preferences).mode == .dark)
  }

  @Test("a refused write leaves the choice as it was")
  func aRefusedWriteChangesNothing() throws {
    let store = ThemeModeStore(preferences: UnreadablePreferences())

    #expect(throws: UnreadablePreferences.Failure.self) { try store.set(.light) }
    #expect(store.mode == .dark)
  }

  @Test("an observer sees the current choice, then each change, and a reset goes back to Dark")
  func observersFollowTheChoice() async throws {
    let store = ThemeModeStore(preferences: preferences)
    var modes = store.observe().makeAsyncIterator()
    #expect(await modes.next() == .dark)

    try store.set(.light)
    #expect(await modes.next() == .light)

    store.reset()
    #expect(await modes.next() == .dark)
    #expect(store.mode == .dark)
  }
}

/// Preferences whose every read and write throws.
private struct UnreadablePreferences: AutoDownloadPreferences {
  struct Failure: Error {}

  func getString(_ key: String) throws -> String? { throw Failure() }
  func putString(_ key: String, _ value: String) throws { throw Failure() }
  func putStrings(_ values: [String: String]) throws { throw Failure() }
}

/// Preferences whose first read throws, as a Keychain item does while the phone is locked.
private final class FailsOnce: AutoDownloadPreferences {
  private let reads = OSAllocatedUnfairLock(initialState: 0)
  private let stored: String

  init(stored: String) { self.stored = stored }

  func getString(_ key: String) throws -> String? {
    let read = reads.withLock { count -> Int in
      count += 1
      return count
    }
    if read == 1 { throw UnreadablePreferences.Failure() }
    return stored
  }

  func putString(_ key: String, _ value: String) throws {}
  func putStrings(_ values: [String: String]) throws {}
}
