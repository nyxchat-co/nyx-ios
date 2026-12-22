import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `PendingBackupRequestStore`: nyx-android has no test of its own for it; these are the cases of
/// `PendingInviteStoreTests` that its doc names (the request waits, is claimed once, and is
/// forgotten after the hour), plus a reader that follows it as Android's flow does.
@Suite(.timeLimit(.minutes(1)))
struct PendingBackupRequestStoreTests {
  private let clock = ManualClock(wallMillis: 0)
  private let store: PendingBackupRequestStore

  init() {
    store = PendingBackupRequestStore(clock: clock)
  }

  private func awaitingNow() async -> Bool {
    var iterator = store.awaiting.makeAsyncIterator()
    return await iterator.next() ?? false
  }

  @Test("nothing waits until a request is offered")
  func nothingWaits() async {
    #expect(await !awaitingNow())
    #expect(!store.claim())
  }

  @Test("an offer waits and is claimed once")
  func offerWaitsAndIsClaimedOnce() async {
    store.offer()

    #expect(await awaitingNow())
    #expect(store.claim())
    #expect(!store.claim())
    #expect(await !awaitingNow())
  }

  @Test("a newer offer replaces the older, and is one request")
  func newerOfferReplaces() {
    store.offer()
    store.offer()

    #expect(store.claim())
    #expect(!store.claim())
  }

  @Test("a claim within the hour gets the request, one after it gets nothing")
  func claimWithinTheHour() {
    store.offer()
    clock.advance(by: PendingBackupRequestStore.timeToLive)
    #expect(store.claim())

    store.offer()
    clock.advance(by: PendingBackupRequestStore.timeToLive + .nanoseconds(1))
    #expect(!store.claim())
  }

  @Test("a request older than the hour is not awaiting any more")
  func requestOlderThanTheHour() async {
    store.offer()
    #expect(await awaitingNow())

    clock.advance(by: PendingBackupRequestStore.timeToLive + .nanoseconds(1))

    #expect(await !awaitingNow())
  }

  @Test("a newer offer starts its hour again")
  func newerOfferStartsTheHourAgain() {
    store.offer()
    clock.advance(by: .seconds(3_000))
    store.offer()
    clock.advance(by: .seconds(3_000))

    #expect(store.claim())
  }

  @Test("a reader sees the request, each change after it and nothing twice")
  func readerSeesEveryChangeOnce() async {
    var iterator = store.awaiting.makeAsyncIterator()
    #expect(await iterator.next() == false)

    store.offer()
    #expect(await iterator.next() == true)

    // another offer while one waits is no change
    store.offer()
    #expect(store.claim())
    #expect(await iterator.next() == false)
  }

  @Test("a reader that came late sees the request that waits")
  func lateReaderSeesTheRequest() async {
    store.offer()

    var iterator = store.awaiting.makeAsyncIterator()

    #expect(await iterator.next() == true)
  }

  @Test("a reader that is gone is forgotten")
  func goneReaderIsForgotten() async {
    do {
      var iterator = store.awaiting.makeAsyncIterator()
      _ = await iterator.next()
      #expect(store.readerCount == 1)
    }

    #expect(await waitUntil { store.readerCount == 0 })
  }
}
