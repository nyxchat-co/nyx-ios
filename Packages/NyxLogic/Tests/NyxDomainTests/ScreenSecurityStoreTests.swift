import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ScreenSecurityStore`: on by default, off only by the user's choice, and on whenever it cannot
/// tell.
@Suite(.timeLimit(.minutes(1)))
struct ScreenSecurityStoreTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  @Test(
    "should be on before a choice, for a damaged entry, and when the preferences cannot be read",
    arguments: [nil, "yes", "FALSE", ""])
  func onByDefault(stored: String?) {
    #expect(ScreenSecurityStore(preferences: preferences).isEnabled)

    preferences.values = stored.map { [ScreenSecurityStore.key: $0] } ?? [:]
    #expect(ScreenSecurityStore(preferences: preferences).isEnabled)
    #expect(ScreenSecurityStore(preferences: Unreadable()).isEnabled)
  }

  @Test("should keep an off switch under its key, and read it after the store is made again")
  func offIsKept() throws {
    let store = ScreenSecurityStore(preferences: preferences)

    try store.set(false)

    #expect(!store.isEnabled)
    #expect(preferences.values == ["screen_security_enabled": "false"])
    #expect(!ScreenSecurityStore(preferences: preferences).isEnabled)
  }

  @Test("should leave the choice as it was when the write is refused")
  func refusedWriteChangesNothing() {
    let store = ScreenSecurityStore(preferences: Unreadable())

    #expect(throws: Unreadable.Failure.self) { try store.set(false) }
    #expect(store.isEnabled)
  }

  @Test("should tell an observer each change, and go back to on when reset")
  func observersFollowTheChoice() async throws {
    let store = ScreenSecurityStore(preferences: preferences)
    var values = store.observe().makeAsyncIterator()
    #expect(await values.next() == true)

    try store.set(false)
    #expect(await values.next() == false)

    store.reset()
    #expect(await values.next() == true)
  }
}

private struct Unreadable: AutoDownloadPreferences {
  struct Failure: Error {}

  func getString(_ key: String) throws -> String? { throw Failure() }
  func putString(_ key: String, _ value: String) throws { throw Failure() }
  func putStrings(_ values: [String: String]) throws { throw Failure() }
}
