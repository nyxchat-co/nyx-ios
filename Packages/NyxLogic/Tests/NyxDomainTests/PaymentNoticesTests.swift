import NyxLogicTestSupport
import Testing

@testable import NyxDomain

struct PaymentNoticesTests {
  @Test(
    "a chat is in the set from its refusal until it is cleared, a change is seen once and a restart keeps it"
  )
  func setChanges() async {
    let preferences = InMemoryAutoDownloadPreferences()
    let notices = PreferencesPaymentNotices(preferences: preferences)
    var seen = notices.observe().makeAsyncIterator()

    #expect(await seen.next() == [])
    notices.needsSubscription(conversationID: "a")
    notices.needsSubscription(conversationID: "a")
    #expect(await seen.next() == ["a"])
    notices.needsSubscription(conversationID: "b")
    #expect(await seen.next() == ["a", "b"])
    notices.cleared(conversationID: "c")
    notices.cleared(conversationID: "a")
    #expect(await seen.next() == ["b"])
    #expect(PreferencesPaymentNotices(preferences: preferences).parked() == ["b"])
  }
}
