import Foundation
import NyxFoundation
import Testing

@testable import NyxDomain

struct UnpaidCodeStoreTests {
  private let clock = ManualClock(wallMillis: 0)
  private let code = Data([1, 2, 3])

  private func attempt(did: String = "did:peer:2.EzFirst") -> CodeAttempt {
    CodeAttempt(code: code, claim: Data([4]), did: did)
  }

  @Test("an attempt waits for a day from its first refusal")
  func waitsForADay() {
    let store = UnpaidCodeStore(clock: clock)
    store.keep(attempt())
    clock.advance(by: UnpaidCodeStore.timeToLive)
    store.keep(attempt(did: "did:peer:2.EzSecond"))

    #expect(store.attempt(for: code)?.did == "did:peer:2.EzFirst")
    #expect(store.attempt(for: Data([9])) == nil)

    clock.advance(by: .nanoseconds(1))
    #expect(store.attempt(for: code) == nil)
  }

  @Test("a forgotten attempt is gone")
  func forgets() {
    let store = UnpaidCodeStore(clock: clock)
    store.keep(attempt())

    store.forget(code)

    #expect(store.attempt(for: code) == nil)
  }
}
