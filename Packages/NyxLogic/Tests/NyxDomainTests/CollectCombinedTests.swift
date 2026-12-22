import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `collectCombined(_:_:_:)`, Kotlin's `combine` of two flows as the chat's and the viewer's view
/// models collect a conversation with its messages: nothing until each stream has a value, a nil
/// value included, then every value of either with the latest of the other, until both end; an
/// error of either ends it, and so does cancelling the caller.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CollectCombinedTests {
  private struct Gone: Error {}

  /// One pair as `receive` got it, nil spelled out so pairs compare.
  private struct Pair: Equatable {
    let first: String
    let second: Int
  }

  @Test("should wait for a value of each, a nil one included, then hand on every change")
  func combinesLatest() async throws {
    let (first, firstFeed) = AsyncThrowingStream<String?, any Error>.makeStream()
    let (second, secondFeed) = AsyncThrowingStream<Int, any Error>.makeStream()
    var pairs: [Pair] = []
    let collection = Task { @MainActor in
      try await collectCombined(first, second) { name, count in
        pairs.append(Pair(first: name ?? "nil", second: count))
      }
    }

    secondFeed.yield(1)
    for _ in 0..<10 { await Task.yield() }
    #expect(pairs.isEmpty)

    firstFeed.yield(nil)
    #expect(await waitUntil { pairs.count == 1 })
    secondFeed.yield(2)
    #expect(await waitUntil { pairs.count == 2 })
    firstFeed.yield("a")
    #expect(await waitUntil { pairs.count == 3 })
    #expect(
      pairs == [
        Pair(first: "nil", second: 1), Pair(first: "nil", second: 2), Pair(first: "a", second: 2),
      ])

    firstFeed.finish()
    secondFeed.yield(3)
    #expect(await waitUntil { pairs.count == 4 })
    #expect(pairs.last == Pair(first: "a", second: 3))
    secondFeed.finish()
    try await collection.value
  }

  @Test("should end with the error of either stream while the other is still open")
  func endsWithError() async {
    let failing: AsyncThrowingStream<String, any Error> = TestStreams.failing(Gone())
    let (second, secondFeed) = AsyncThrowingStream<Int, any Error>.makeStream()
    secondFeed.yield(1)
    var received = 0

    await #expect(throws: Gone.self) {
      try await collectCombined(failing, second) { _, _ in received += 1 }
    }
    #expect(received == 0)
  }

  @Test("should stop reading both streams, and end, when the caller is cancelled")
  func stopsOnCancel() async {
    let (first, firstFeed) = AsyncThrowingStream<String, any Error>.makeStream()
    let (second, secondFeed) = AsyncThrowingStream<Int, any Error>.makeStream()
    var received = 0
    let collection = Task { @MainActor in
      try await collectCombined(first, second) { _, _ in received += 1 }
    }
    firstFeed.yield("a")
    secondFeed.yield(1)
    #expect(await waitUntil { received == 1 })

    collection.cancel()
    _ = await collection.result

    firstFeed.yield("b")
    secondFeed.yield(2)
    #expect(received == 1)
  }
}
