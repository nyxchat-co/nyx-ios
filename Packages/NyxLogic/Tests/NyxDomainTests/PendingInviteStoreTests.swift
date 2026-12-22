import NyxFoundation
import Testing

@testable import NyxDomain

/// `PendingInviteStore`: nyx-android's `PendingInviteStoreTest`, case for case, under its names.
/// Android's `awaiting.first()` is `awaiting` read for its first element here.
@Suite(.timeLimit(.minutes(1)))
struct PendingInviteStoreTests {
  private let clock = ManualClock(wallMillis: 0)
  private let store: PendingInviteStore

  init() {
    store = PendingInviteStore(clock: clock)
  }

  private func awaitingNow() async -> String? {
    var iterator = store.awaiting.makeAsyncIterator()
    return await iterator.next() ?? nil
  }

  @Test("an offer waits and is claimed once")
  func offerWaitsAndIsClaimedOnce() async {
    store.offer("code")

    #expect(await awaitingNow() == "code")
    #expect(store.claim(expected: "code") == "code")
    #expect(store.claim(expected: "code") == nil)
    #expect(await awaitingNow() == nil)
  }

  @Test("cancel forgets the offer")
  func cancelForgets() async {
    store.offer("code")

    store.cancel()

    #expect(await awaitingNow() == nil)
    #expect(store.claim(expected: "code") == nil)
  }

  @Test("a newer offer replaces the older")
  func newerOfferReplaces() {
    store.offer("one")
    store.offer("two")

    #expect(store.claim(expected: "two") == "two")
  }

  @Test("a claim within the hour gets the code, one after it gets nothing")
  func claimWithinTheHour() {
    store.offer("fresh")
    clock.advance(by: PendingInviteStore.timeToLive)
    #expect(store.claim(expected: "fresh") == "fresh")

    store.offer("old")
    clock.advance(by: PendingInviteStore.timeToLive + .nanoseconds(1))
    #expect(store.claim(expected: "old") == nil)
  }

  @Test("a claim for another code gets nothing and leaves the offer waiting")
  func claimForAnotherCode() async {
    store.offer("shown")

    #expect(store.claim(expected: "other") == nil)

    #expect(await awaitingNow() == "shown")
    #expect(store.claim(expected: "shown") == "shown")
  }

  @Test("an offer older than the hour is not awaiting any more")
  func offerOlderThanTheHour() async {
    store.offer("old")
    #expect(await awaitingNow() == "old")

    clock.advance(by: PendingInviteStore.timeToLive + .nanoseconds(1))

    #expect(await awaitingNow() == nil)
  }

  @Test("a reader sees the offer, each change after it and nothing twice")
  func readerSeesEveryChangeOnce() async {
    var iterator = store.awaiting.makeAsyncIterator()
    #expect(await iterator.next() == .some(nil))

    store.offer("one")
    #expect(await iterator.next() == "one")

    // the same code again is no change
    store.offer("one")
    store.offer("two")
    #expect(await iterator.next() == "two")

    #expect(store.claim(expected: "two") == "two")
    #expect(await iterator.next() == .some(nil))
  }

  @Test("isWaiting forgets an offer that lapsed and tells the readers")
  func isWaitingForgetsALapsedOffer() async {
    var iterator = store.awaiting.makeAsyncIterator()
    #expect(await iterator.next() == .some(nil))
    #expect(!store.isWaiting)

    store.offer("code")
    #expect(await iterator.next() == "code")
    clock.advance(by: PendingInviteStore.timeToLive)
    #expect(store.isWaiting)

    clock.advance(by: .nanoseconds(1))
    #expect(!store.isWaiting)
    #expect(await iterator.next() == .some(nil))
    #expect(store.claim(expected: "code") == nil)
  }
}
