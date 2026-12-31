import NyxLogicTestSupport
import Testing

@testable import NyxDomain

private final class Preferences: AutoDownloadPreferences, @unchecked Sendable {
  var value: String?

  init(_ value: String? = nil) { self.value = value }

  func getString(_ key: String) -> String? { value }
  func putString(_ key: String, _ value: String) { self.value = value }
  func putStrings(_ values: [String: String]) { value = values.values.first ?? value }
}

/// The lifetime new chats start with, and what a chat that has just come to life is given.
struct NewChatTimerTests {
  @Test(
    "the stored lifetime is read only when it is one the app offers",
    arguments: [
      (nil, 0), ("0", 0), ("3600", 3_600), ("86400", 86_400), ("7", 0), ("-60", 0), ("soon", 0),
    ] as [(String?, Int)])
  func readsOnlyOfferedLifetimes(stored: String?, expected: Int) {
    #expect(NewChatTimerStore(preferences: Preferences(stored)).secs == expected)
  }

  @Test("a chosen lifetime is read back at once")
  func setIsRead() throws {
    let store = NewChatTimerStore(preferences: Preferences())

    try store.set(604_800)

    #expect(store.secs == 604_800)
  }

  @Test("a new chat gets the lifetime set for new chats, and none when there is none")
  func appliesOnlyAChosenLifetime() async {
    let outbox = FakeControlOutboxRepository()
    let preferences = Preferences()
    let useCase = ApplyDefaultChatTimerUseCase(
      store: NewChatTimerStore(preferences: preferences),
      setChatTimer: SetChatTimerUseCase(
        repository: outbox, flush: FlushControlOutboxUseCase(repository: outbox)))

    await useCase(conversationId: "c1")
    #expect(outbox.calls.filter { if case .setChatTimer = $0 { true } else { false } }.isEmpty)

    preferences.value = "86400"
    await useCase(conversationId: "c2")
    #expect(outbox.calls.contains(.setChatTimer(conversationId: "c2", secs: 86_400)))
  }
}
