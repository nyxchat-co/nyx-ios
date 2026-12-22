import NyxFoundation
import Testing

@testable import NyxDomain

/// `PendingVerifyLinkStore`: nyx-android's `PendingVerifyLinkStoreTest`, case for case.
@Suite(.timeLimit(.minutes(1)))
struct PendingVerifyLinkStoreTests {
  private let clock = ManualClock(wallMillis: 0)
  private let store: PendingVerifyLinkStore

  init() {
    store = PendingVerifyLinkStore(clock: clock)
  }

  private func awaitingNow() async -> String? {
    var iterator = store.awaiting.makeAsyncIterator()
    return await iterator.next() ?? nil
  }

  @Test("an offer waits until it is cancelled")
  func offerWaitsUntilCancelled() async {
    store.offer("link")
    #expect(await awaitingNow() == "link")

    store.cancel()

    #expect(await awaitingNow() == nil)
  }

  @Test("a newer offer replaces the older")
  func newerOfferReplaces() async {
    store.offer("one")
    store.offer("two")

    #expect(await awaitingNow() == "two")
  }

  @Test("an offer is forgotten after the hour")
  func forgottenAfterTheHour() async {
    store.offer("link")
    clock.advance(by: PendingVerifyLinkStore.timeToLive)
    #expect(await awaitingNow() == "link")

    clock.advance(by: .nanoseconds(1))
    #expect(await awaitingNow() == nil)
  }
}
