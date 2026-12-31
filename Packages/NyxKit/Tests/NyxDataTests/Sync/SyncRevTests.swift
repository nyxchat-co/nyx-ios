import NyxPersistence
import Testing

/// A revision another device sends has a ceiling, so no value can pin a setting for good.
@Suite(.timeLimit(.minutes(1)))
struct SyncRevTests {
  private static let now: Int64 = 1_800_000_000_000
  private static let ceiling = now + SyncStore.maxRevAhead

  struct Case: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var held: Int64?
    let received: Int64
    let taken: Bool
  }

  @Test(
    "a received revision is taken up to the ceiling, over a stored one that is past it",
    arguments: [
      Case(testDescription: "the first", received: now, taken: true),
      Case(testDescription: "at the ceiling", received: ceiling, taken: true),
      Case(testDescription: "past the ceiling", received: ceiling + 1, taken: false),
      Case(testDescription: "the largest number", received: .max, taken: false),
      Case(testDescription: "not above the stored one", held: now + 5, received: now, taken: false),
      Case(testDescription: "after a poisoned one", held: .max, received: now, taken: true),
    ])
  func received(_ one: Case) async throws {
    let db = try TestDatabase()
    let store = SyncStore(database: db.database)
    if let held = one.held {
      // Written by a clock that could hold it, as a build with no ceiling did
      _ = try await store.raiseRev("k", to: held, now: held - SyncStore.maxRevAhead)
    }

    #expect(try await store.raiseRev("k", to: one.received, now: Self.now) == one.taken)
    #expect(try await store.rev("k") == (one.taken ? one.received : one.held))
  }

  @Test(
    "the next revision follows the stored one, and starts again from the clock past the ceiling",
    arguments: [
      (held: Int64(0), next: now), (held: now + 5, next: now + 6), (held: .max, next: now),
    ])
  func next(held: Int64, next: Int64) async throws {
    let db = try TestDatabase()
    let store = SyncStore(database: db.database)
    if held > 0 { _ = try await store.raiseRev("k", to: held, now: held - SyncStore.maxRevAhead) }

    #expect(try await store.nextRev("k", now: Self.now) == next)
  }
}
